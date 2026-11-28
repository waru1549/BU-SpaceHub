import { supabase } from '../config/supabase.js';
import { AppError } from '../middleware/error.middleware.js';

// หา resource_id จากรหัสทรัพยากร (รหัสมาจาก tool list_resources) | คืน null ถ้าไม่พบ
export const findResourceByCode = async (code) => {
  const { data, error } = await supabase
    .from('resources')
    .select('resource_id, resource_code, resource_name, location')
    .eq('resource_code', code)
    .maybeSingle();
  if (error) throw new AppError('Database query failed', 500, error);
  return data;
};

export const prepareAction = (userId, sessionId, actionType, payload) =>
  supabase.rpc('fn_chat_prepare_action', {
    p_user_id: userId,
    p_session_id: sessionId,
    p_action_type: actionType,
    p_payload: payload,
  });

export const confirmAction = (actionId, userId) =>
  supabase.rpc('fn_chat_confirm_action', { p_action_id: actionId, p_user_id: userId });

export const cancelAction = (actionId, userId) =>
  supabase.rpc('fn_chat_cancel_action', { p_action_id: actionId, p_user_id: userId });

export const getAction = async (actionId) => {
  const { data, error } = await supabase
    .from('chat_pending_actions')
    .select('action_id, action_type, payload, action_status, expires_at')
    .eq('action_id', actionId)
    .maybeSingle();
  if (error) throw new AppError('Database query failed', 500, error);
  return data;
};
