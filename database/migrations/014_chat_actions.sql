-- =====================================================
-- 014_chat_actions.sql  (แจ้งซ่อมผ่านแชต AI)
-- หลักการ: AI "เตรียม" คำขอ (PENDING) -> ผู้ใช้กดยืนยันเองในหน้าแชต -> ระบบเรียก fn_maintenance_create_booking เดิม
--  * เนื้อหาคำขอถูกเก็บฝั่งเซิร์ฟเวอร์ ผู้ใช้/AI แก้หลังแสดงตัวอย่างไม่ได้ (ยืนยันด้วย action_id เท่านั้น)
--  * ผูกกับ user_id, หมดอายุ 10 นาที, ใช้ได้ครั้งเดียว, เปิดค้างได้ไม่เกิน 3 รายการต่อผู้ใช้
--  * ทุกฟังก์ชันเรียกได้เฉพาะ service_role (BE) | รันซ้ำได้ (idempotent)
-- =====================================================

CREATE TABLE IF NOT EXISTS chat_pending_actions (
  action_id         UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id           BIGINT      NOT NULL REFERENCES users(user_id) ON UPDATE CASCADE ON DELETE CASCADE,
  session_id        TEXT        NOT NULL,
  action_type       TEXT        NOT NULL,
  payload           JSONB       NOT NULL,
  action_status     TEXT        NOT NULL DEFAULT 'PENDING',
  result_booking_id BIGINT      REFERENCES maintenance_bookings(booking_id) ON UPDATE CASCADE ON DELETE SET NULL,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at        TIMESTAMPTZ NOT NULL DEFAULT now() + interval '10 minutes',
  resolved_at       TIMESTAMPTZ,
  CONSTRAINT chk_chat_action_type   CHECK (action_type IN ('MAINTENANCE_CREATE')),
  CONSTRAINT chk_chat_action_status CHECK (action_status IN ('PENDING','CONFIRMED','CANCELLED')),
  CONSTRAINT chk_chat_action_payload CHECK (jsonb_typeof(payload) = 'object')
);
CREATE INDEX IF NOT EXISTS idx_chat_actions_user ON chat_pending_actions (user_id, action_status, expires_at);

-- 1) เตรียมคำขอ: ยกเลิกรายการค้างเดิมของ session เดียวกัน (กันเด้งซ้ำ) และจำกัดค้างได้ไม่เกิน 3 รายการ/ผู้ใช้
CREATE OR REPLACE FUNCTION fn_chat_prepare_action(
  p_user_id BIGINT, p_session_id TEXT, p_action_type TEXT, p_payload JSONB
) RETURNS UUID
LANGUAGE plpgsql AS $$
DECLARE v_id UUID;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM users WHERE user_id = p_user_id AND user_status = 'ACTIVE') THEN
    RAISE EXCEPTION 'USER_NOT_ACTIVE';
  END IF;
  UPDATE chat_pending_actions
     SET action_status = 'CANCELLED', resolved_at = now()
   WHERE user_id = p_user_id AND session_id = p_session_id AND action_type = p_action_type
     AND action_status = 'PENDING';
  IF (SELECT count(*) FROM chat_pending_actions
       WHERE user_id = p_user_id AND action_status = 'PENDING' AND expires_at > now()) >= 3 THEN
    RAISE EXCEPTION 'TOO_MANY_PENDING';
  END IF;
  INSERT INTO chat_pending_actions (user_id, session_id, action_type, payload)
  VALUES (p_user_id, p_session_id, p_action_type, p_payload)
  RETURNING action_id INTO v_id;
  RETURN v_id;
END $$;

-- 2) ยืนยัน: ล็อกแถว ตรวจเจ้าของ/สถานะ/เวลา แล้วสร้างงานซ่อมด้วยฟังก์ชันเดิม ใน transaction เดียว
--    ถ้ากติกาของงานซ่อมไม่ผ่าน (เช่น ALREADY_REPORTED) ฟังก์ชัน RAISE และทุกอย่างย้อนกลับ (คำขอยัง PENDING จนหมดอายุ)
CREATE OR REPLACE FUNCTION fn_chat_confirm_action(p_action_id UUID, p_user_id BIGINT)
RETURNS TABLE (new_booking_id BIGINT, new_booking_code TEXT, new_status TEXT)
LANGUAGE plpgsql AS $$
DECLARE
  a chat_pending_actions%ROWTYPE;
  r RECORD;
BEGIN
  SELECT * INTO a FROM chat_pending_actions WHERE action_id = p_action_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ACTION_NOT_FOUND'; END IF;
  IF a.user_id <> p_user_id THEN RAISE EXCEPTION 'ACTION_FORBIDDEN'; END IF;
  IF a.action_status <> 'PENDING' THEN RAISE EXCEPTION 'ACTION_NOT_PENDING'; END IF;
  IF a.expires_at <= now() THEN RAISE EXCEPTION 'ACTION_EXPIRED'; END IF;

  IF a.action_type = 'MAINTENANCE_CREATE' THEN
    SELECT * INTO r FROM fn_maintenance_create_booking(
      p_user_id,
      NULLIF(a.payload->>'resource_id','')::BIGINT,
      a.payload->>'location',
      a.payload->>'title',
      a.payload->>'description');
  ELSE
    RAISE EXCEPTION 'ACTION_UNSUPPORTED';
  END IF;

  UPDATE chat_pending_actions
     SET action_status = 'CONFIRMED', result_booking_id = r.new_booking_id, resolved_at = now()
   WHERE action_id = p_action_id;

  new_booking_id := r.new_booking_id; new_booking_code := r.new_booking_code; new_status := r.new_status;
  RETURN NEXT;
END $$;

-- 3) ยกเลิกคำขอ (เฉพาะเจ้าของ และเฉพาะที่ยัง PENDING)
CREATE OR REPLACE FUNCTION fn_chat_cancel_action(p_action_id UUID, p_user_id BIGINT)
RETURNS BOOLEAN
LANGUAGE plpgsql AS $$
DECLARE v_n INT;
BEGIN
  UPDATE chat_pending_actions
     SET action_status = 'CANCELLED', resolved_at = now()
   WHERE action_id = p_action_id AND user_id = p_user_id AND action_status = 'PENDING';
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n = 1;
END $$;

REVOKE ALL ON chat_pending_actions FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON chat_pending_actions TO service_role;
REVOKE ALL ON FUNCTION fn_chat_prepare_action(BIGINT, TEXT, TEXT, JSONB) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION fn_chat_confirm_action(UUID, BIGINT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION fn_chat_cancel_action(UUID, BIGINT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION fn_chat_prepare_action(BIGINT, TEXT, TEXT, JSONB) TO service_role;
GRANT EXECUTE ON FUNCTION fn_chat_confirm_action(UUID, BIGINT) TO service_role;
GRANT EXECUTE ON FUNCTION fn_chat_cancel_action(UUID, BIGINT) TO service_role;
ALTER TABLE chat_pending_actions ENABLE ROW LEVEL SECURITY;
