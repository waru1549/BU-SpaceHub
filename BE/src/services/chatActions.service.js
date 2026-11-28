import { AppError } from '../middleware/error.middleware.js';
import * as repo from '../repositories/chatActions.repository.js';
import * as maintenanceRepo from '../repositories/maintenance.repository.js';
import { CREATE_ERRORS as MAINTENANCE_CREATE_ERRORS } from './maintenance.service.js';

// ---------------------------------------------------------------------------
// การทำรายการผ่านแชต: AI "เตรียม" คำขอ -> ผู้ใช้กดยืนยันเอง -> ระบบสร้างรายการด้วยฟังก์ชันเดิมของโมดูล
// ตอนนี้รองรับเฉพาะ MAINTENANCE_CREATE (แจ้งซ่อม)
// ---------------------------------------------------------------------------

const ACTION_ERRORS = {
  ACTION_NOT_FOUND: [404, 'ไม่พบคำขอนี้ หรือหมดอายุไปแล้ว กรุณาแจ้งความต้องการใหม่'],
  ACTION_FORBIDDEN: [403, 'คำขอนี้ไม่ใช่ของคุณ'],
  ACTION_NOT_PENDING: [409, 'คำขอนี้ถูกยืนยันหรือยกเลิกไปแล้ว'],
  ACTION_EXPIRED: [410, 'คำขอหมดอายุแล้ว (เกิน 10 นาที) กรุณาแจ้งความต้องการใหม่'],
  ACTION_UNSUPPORTED: [400, 'ไม่รองรับประเภทคำขอนี้'],
  USER_NOT_ACTIVE: [403, 'บัญชีของคุณไม่สามารถใช้งานได้'],
  TOO_MANY_PENDING: [429, 'มีคำขอรอยืนยันค้างอยู่หลายรายการ กรุณายืนยันหรือยกเลิกก่อน'],
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const translate = (error, ...maps) => {
  for (const map of maps) {
    const hit = map[error?.message];
    if (hit) throw new AppError(hit[1], hit[0]);
  }
  throw new AppError('Database operation failed', 500, error);
};

const actorId = (user) => {
  const id = Number(user?.userId);
  if (!Number.isInteger(id) || id < 1) throw new AppError('Invalid session user', 500);
  return id;
};

const text = (v) => (typeof v === 'string' ? v.trim() : '');

// ผลลัพธ์ที่ส่งกลับให้ LLM เมื่อข้อมูลยังไม่ครบ/ไม่ถูกต้อง (ไม่สร้างคำขอ)
const invalid = (message) => ({ data: { status: 'INVALID', message }, queries: [] });

// เรียกจาก tool prepare_maintenance_request | คืน { data, queries, action? }
export const prepareMaintenance = async (user, sessionId, args) => {
  const title = text(args.title);
  const description = text(args.description);
  const location = text(args.location);
  const code = text(args.resource_code);

  if (title.length < 3 || title.length > 255) return invalid('หัวข้อต้องยาว 3-255 ตัวอักษร ให้ถามผู้ใช้เพิ่ม');
  if (description.length < 10 || description.length > 2000) {
    return invalid('รายละเอียดอาการต้องยาว 10-2000 ตัวอักษร ให้ถามผู้ใช้เพิ่ม ห้ามแต่งเอง');
  }
  if (location.length > 255) return invalid('สถานที่ต้องไม่เกิน 255 ตัวอักษร');

  let resource = null;
  if (code) {
    resource = await repo.findResourceByCode(code);
    if (!resource) return invalid(`ไม่พบรหัสทรัพยากร ${code.slice(0, 40)} ให้เรียก list_resources เพื่อหารหัสที่ถูกต้อง หรือให้ผู้ใช้ระบุสถานที่แทน`);
  }
  if (!resource && !location) return invalid('ต้องมีทรัพยากร (resource_code) หรือสถานที่ อย่างน้อยหนึ่งอย่าง ให้ถามผู้ใช้เพิ่ม');

  const payload = {
    resource_id: resource?.resource_id ?? null,
    resource_code: resource?.resource_code ?? null,
    resource_name: resource?.resource_name ?? null,
    location: location || null,
    title,
    description,
  };

  const { data: actionId, error } = await repo.prepareAction(actorId(user), sessionId, 'MAINTENANCE_CREATE', payload);
  if (error) translate(error, ACTION_ERRORS);
  const row = await repo.getAction(actionId);

  const preview = {
    action_id: actionId,
    action_type: 'MAINTENANCE_CREATE',
    expires_at: row?.expires_at ?? null,
    summary: {
      resource: resource ? `${resource.resource_name} (${resource.resource_code})` : null,
      location: payload.location,
      title,
      description,
    },
  };
  return {
    data: {
      status: 'AWAITING_CONFIRMATION',
      note: 'สร้างคำขอรอยืนยันแล้ว แต่ยังไม่ได้ส่งเรื่องจริง ให้บอกผู้ใช้ตรวจรายละเอียดในการ์ดด้านล่างในแชตนี้แล้วกดปุ่ม "ยืนยันแจ้งซ่อม" เอง ห้ามบอกว่าแจ้งซ่อมสำเร็จแล้ว',
      summary: preview.summary,
    },
    queries: [{
      view: 'chat_pending_actions',
      sql: "SELECT fn_chat_prepare_action(<user_id>, <session_id>, 'MAINTENANCE_CREATE', <payload>);  -- ยังไม่สร้างงานซ่อมจนกว่าผู้ใช้กดยืนยัน",
      rows: 1,
    }],
    action: preview,
  };
};

export const confirm = async (user, actionId) => {
  if (!UUID.test(String(actionId))) throw new AppError('action id ไม่ถูกต้อง', 400);
  const { data, error } = await repo.confirmAction(actionId, actorId(user));
  if (error) translate(error, ACTION_ERRORS, MAINTENANCE_CREATE_ERRORS);
  const created = data?.[0];
  const row = created ? await maintenanceRepo.getRequestById(created.new_booking_id) : null;
  return {
    booking_id: created?.new_booking_id ?? null,
    booking_code: created?.new_booking_code ?? null,
    status: created?.new_status ?? null,
    title: row?.repair_title ?? null,
  };
};

export const cancel = async (user, actionId) => {
  if (!UUID.test(String(actionId))) throw new AppError('action id ไม่ถูกต้อง', 400);
  const { data, error } = await repo.cancelAction(actionId, actorId(user));
  if (error) translate(error, ACTION_ERRORS);
  if (data !== true) throw new AppError('ไม่พบคำขอที่รอยืนยัน หรือถูกดำเนินการไปแล้ว', 409);
  return { cancelled: true };
};
