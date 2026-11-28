-- 014_test.sql : ทดสอบแจ้งซ่อมผ่านแชต (ROLLBACK ท้ายไฟล์ ไม่ทิ้งข้อมูล)
-- รันทั้งไฟล์ใน Supabase SQL Editor แล้วดูตารางผลลัพธ์ล่างสุด (ทุกแถวต้องเป็น PASS)
BEGIN;
CREATE TEMP TABLE t_res (n INT, name TEXT, ok BOOLEAN, detail TEXT) ON COMMIT DROP;
CREATE TEMP TABLE t_ctx (k TEXT PRIMARY KEY, v TEXT) ON COMMIT DROP;

CREATE FUNCTION pg_temp.err(q TEXT) RETURNS TEXT LANGUAGE plpgsql AS $$
BEGIN EXECUTE q; RETURN 'OK'; EXCEPTION WHEN OTHERS THEN RETURN SQLERRM; END $$;

-- ข้อมูลทดสอบ: นักศึกษา A, B (ACTIVE), C (ACTIVE สำหรับทดสอบเพดาน 3 รายการ), D (INACTIVE)
INSERT INTO users (full_name, email, role_id, user_status) VALUES
 ('TST A','tst-chat-a@example.test',(SELECT role_id FROM user_roles WHERE role_name='USER'),'ACTIVE'),
 ('TST B','tst-chat-b@example.test',(SELECT role_id FROM user_roles WHERE role_name='USER'),'ACTIVE'),
 ('TST C','tst-chat-c@example.test',(SELECT role_id FROM user_roles WHERE role_name='USER'),'ACTIVE'),
 ('TST D','tst-chat-d@example.test',(SELECT role_id FROM user_roles WHERE role_name='USER'),'INACTIVE');
INSERT INTO t_ctx SELECT 'a', user_id::text FROM users WHERE email='tst-chat-a@example.test';
INSERT INTO t_ctx SELECT 'b', user_id::text FROM users WHERE email='tst-chat-b@example.test';
INSERT INTO t_ctx SELECT 'c', user_id::text FROM users WHERE email='tst-chat-c@example.test';
INSERT INTO t_ctx SELECT 'd', user_id::text FROM users WHERE email='tst-chat-d@example.test';
INSERT INTO t_ctx SELECT 'res', MIN(resource_id)::text FROM resources;

-- T1 เตรียมคำขอ -> ได้ action_id และสถานะ PENDING, หมดอายุในอนาคต
DO $$ DECLARE v_id UUID; BEGIN
  v_id := fn_chat_prepare_action((SELECT v::bigint FROM t_ctx WHERE k='a'),'sess-a','MAINTENANCE_CREATE',
    jsonb_build_object('resource_id',(SELECT v::bigint FROM t_ctx WHERE k='res'),'title','แอร์ไม่เย็น','description','แอร์ไม่เย็นมาสองวันแล้ว','location',NULL));
  INSERT INTO t_ctx VALUES ('act1', v_id::text);
  INSERT INTO t_res VALUES (1,'prepare คืน action_id สถานะ PENDING และยังไม่หมดอายุ',
    (SELECT action_status='PENDING' AND expires_at>now() FROM chat_pending_actions WHERE action_id=v_id),'');
END $$;

-- T2 เตรียมซ้ำใน session เดียวกัน -> รายการเดิมถูกยกเลิก เหลือ PENDING 1 รายการ
DO $$ DECLARE v_id UUID; BEGIN
  v_id := fn_chat_prepare_action((SELECT v::bigint FROM t_ctx WHERE k='a'),'sess-a','MAINTENANCE_CREATE',
    jsonb_build_object('resource_id',(SELECT v::bigint FROM t_ctx WHERE k='res'),'title','แอร์ไม่เย็น','description','แอร์ไม่เย็นมาสองวันแล้ว','location',NULL));
  UPDATE t_ctx SET v=v_id::text WHERE k='act1';
  INSERT INTO t_res VALUES (2,'prepare ซ้ำใน session เดียวกันยกเลิกรายการเดิม (PENDING เหลือ 1)',
    (SELECT COUNT(*) FROM chat_pending_actions WHERE user_id=(SELECT v::bigint FROM t_ctx WHERE k='a') AND action_status='PENDING')=1
    AND (SELECT COUNT(*) FROM chat_pending_actions WHERE user_id=(SELECT v::bigint FROM t_ctx WHERE k='a') AND action_status='CANCELLED')=1,'');
END $$;

-- T3 ผู้ใช้อื่นยืนยันไม่ได้
INSERT INTO t_res SELECT 3,'ผู้ใช้ B ยืนยันคำขอของ A ไม่ได้ (ACTION_FORBIDDEN)',
  r='ACTION_FORBIDDEN', r FROM (SELECT pg_temp.err(format('SELECT * FROM fn_chat_confirm_action(%L::uuid,%s)',
    (SELECT v FROM t_ctx WHERE k='act1'), (SELECT v FROM t_ctx WHERE k='b'))) AS r) q;

-- T4 เจ้าของยืนยัน -> สร้างงานซ่อมจริง สถานะ PENDING และคำขอเป็น CONFIRMED
DO $$ DECLARE v_r TEXT; v_bid BIGINT; BEGIN
  v_r := pg_temp.err(format('SELECT * FROM fn_chat_confirm_action(%L::uuid,%s)',
    (SELECT v FROM t_ctx WHERE k='act1'), (SELECT v FROM t_ctx WHERE k='a')));
  SELECT result_booking_id INTO v_bid FROM chat_pending_actions WHERE action_id=(SELECT v::uuid FROM t_ctx WHERE k='act1');
  INSERT INTO t_res VALUES (4,'เจ้าของยืนยัน: สร้างงานซ่อมสถานะ PENDING และคำขอเป็น CONFIRMED',
    v_r='OK' AND v_bid IS NOT NULL
    AND (SELECT bs.booking_status_name FROM maintenance_bookings mb JOIN booking_status bs USING (booking_status_id) WHERE mb.booking_id=v_bid)='PENDING'
    AND (SELECT repair_title FROM maintenance_bookings WHERE booking_id=v_bid)='แอร์ไม่เย็น'
    AND (SELECT action_status FROM chat_pending_actions WHERE action_id=(SELECT v::uuid FROM t_ctx WHERE k='act1'))='CONFIRMED', v_r);
END $$;

-- T5 ยืนยันซ้ำไม่ได้ (ใช้ได้ครั้งเดียว)
INSERT INTO t_res SELECT 5,'ยืนยันซ้ำไม่ได้ (ACTION_NOT_PENDING)', r='ACTION_NOT_PENDING', r
FROM (SELECT pg_temp.err(format('SELECT * FROM fn_chat_confirm_action(%L::uuid,%s)',
  (SELECT v FROM t_ctx WHERE k='act1'), (SELECT v FROM t_ctx WHERE k='a'))) AS r) q;

-- T6 คำขอหมดอายุแล้วยืนยันไม่ได้
DO $$ DECLARE v_id UUID; v_r TEXT; BEGIN
  v_id := fn_chat_prepare_action((SELECT v::bigint FROM t_ctx WHERE k='b'),'sess-b','MAINTENANCE_CREATE',
    jsonb_build_object('resource_id',NULL,'title','ไฟทางเดินเสีย','description','ไฟทางเดินชั้น 2 ดับทั้งแถว','location','อาคาร A ชั้น 2'));
  UPDATE chat_pending_actions SET expires_at = now() - interval '1 minute' WHERE action_id=v_id;
  v_r := pg_temp.err(format('SELECT * FROM fn_chat_confirm_action(%L::uuid,%s)', v_id, (SELECT v FROM t_ctx WHERE k='b')));
  INSERT INTO t_res VALUES (6,'คำขอหมดอายุยืนยันไม่ได้ (ACTION_EXPIRED)', v_r='ACTION_EXPIRED', v_r);
END $$;

-- T7 ยกเลิก: เจ้าของยกเลิกได้, คนอื่นไม่ได้, ยกเลิกแล้วยืนยันไม่ได้
DO $$ DECLARE v_id UUID; v_other BOOLEAN; v_own BOOLEAN; v_r TEXT; BEGIN
  v_id := fn_chat_prepare_action((SELECT v::bigint FROM t_ctx WHERE k='b'),'sess-b2','MAINTENANCE_CREATE',
    jsonb_build_object('resource_id',NULL,'title','ประตูล็อกไม่ได้','description','ประตูห้อง 204 ล็อกไม่ได้','location','ห้อง 204'));
  v_other := fn_chat_cancel_action(v_id,(SELECT v::bigint FROM t_ctx WHERE k='a'));
  v_own   := fn_chat_cancel_action(v_id,(SELECT v::bigint FROM t_ctx WHERE k='b'));
  v_r := pg_temp.err(format('SELECT * FROM fn_chat_confirm_action(%L::uuid,%s)', v_id, (SELECT v FROM t_ctx WHERE k='b')));
  INSERT INTO t_res VALUES (7,'ยกเลิก: คนอื่นยกเลิกไม่ได้ เจ้าของยกเลิกได้ และยืนยันหลังยกเลิกไม่ได้',
    v_other=false AND v_own=true AND v_r='ACTION_NOT_PENDING', 'other='||v_other||' own='||v_own||' '||v_r);
END $$;

-- T8 ค้างได้ไม่เกิน 3 รายการต่อผู้ใช้ (session ต่างกัน)
DO $$ DECLARE v_r TEXT; i INT; BEGIN
  FOR i IN 1..3 LOOP
    PERFORM fn_chat_prepare_action((SELECT v::bigint FROM t_ctx WHERE k='c'),'sess-c'||i,'MAINTENANCE_CREATE',
      jsonb_build_object('resource_id',NULL,'title','รายการ '||i,'description','รายละเอียดรายการที่ '||i||' ครบถ้วน','location','ห้อง '||i));
  END LOOP;
  v_r := pg_temp.err(format($f$SELECT fn_chat_prepare_action(%s,'sess-c4','MAINTENANCE_CREATE','{"title":"x"}'::jsonb)$f$,(SELECT v FROM t_ctx WHERE k='c')));
  INSERT INTO t_res VALUES (8,'ค้างเกิน 3 รายการไม่ได้ (TOO_MANY_PENDING)', v_r='TOO_MANY_PENDING', v_r);
END $$;

-- T9 กติกางานซ่อมยังบังคับผ่านแชต: A แจ้งทรัพยากรเดิมซ้ำ -> ALREADY_REPORTED และคำขอยัง PENDING (ย้อนกลับทั้งหมด)
DO $$ DECLARE v_id UUID; v_r TEXT; BEGIN
  v_id := fn_chat_prepare_action((SELECT v::bigint FROM t_ctx WHERE k='a'),'sess-a2','MAINTENANCE_CREATE',
    jsonb_build_object('resource_id',(SELECT v::bigint FROM t_ctx WHERE k='res'),'title','แอร์ไม่เย็นอีกแล้ว','description','แจ้งซ้ำทรัพยากรเดิมที่ยังไม่ปิดงาน','location',NULL));
  v_r := pg_temp.err(format('SELECT * FROM fn_chat_confirm_action(%L::uuid,%s)', v_id, (SELECT v FROM t_ctx WHERE k='a')));
  INSERT INTO t_res VALUES (9,'แจ้งซ้ำทรัพยากรเดิมถูกปฏิเสธ (ALREADY_REPORTED) และคำขอยัง PENDING',
    v_r='ALREADY_REPORTED' AND (SELECT action_status FROM chat_pending_actions WHERE action_id=v_id)='PENDING', v_r);
END $$;

-- T10 ผู้ใช้ที่ไม่ ACTIVE เตรียมคำขอไม่ได้
INSERT INTO t_res SELECT 10,'ผู้ใช้ INACTIVE เตรียมคำขอไม่ได้ (USER_NOT_ACTIVE)', r='USER_NOT_ACTIVE', r
FROM (SELECT pg_temp.err(format($f$SELECT fn_chat_prepare_action(%s,'s','MAINTENANCE_CREATE','{"title":"x"}'::jsonb)$f$,(SELECT v FROM t_ctx WHERE k='d'))) AS r) q;

-- T11 ไม่พบ action_id
INSERT INTO t_res SELECT 11,'action_id ที่ไม่มีอยู่ (ACTION_NOT_FOUND)', r='ACTION_NOT_FOUND', r
FROM (SELECT pg_temp.err(format('SELECT * FROM fn_chat_confirm_action(%L::uuid,%s)', gen_random_uuid(), (SELECT v FROM t_ctx WHERE k='a'))) AS r) q;

-- T12 ฟังก์ชันและตารางไม่เปิดให้ anon/authenticated
INSERT INTO t_res VALUES (12,'anon/authenticated เรียกฟังก์ชันและอ่านตารางไม่ได้',
  NOT has_function_privilege('anon','fn_chat_confirm_action(uuid,bigint)','EXECUTE')
  AND NOT has_function_privilege('authenticated','fn_chat_confirm_action(uuid,bigint)','EXECUTE')
  AND NOT has_function_privilege('authenticated','fn_chat_prepare_action(bigint,text,text,jsonb)','EXECUTE')
  AND NOT has_table_privilege('authenticated','chat_pending_actions','SELECT'), '');

SELECT n, name, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, detail FROM t_res ORDER BY n;
ROLLBACK;
