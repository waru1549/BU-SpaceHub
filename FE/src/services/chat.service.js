import { api } from './api.js';

// คืน { session_id, answer, evidence:[{tool,args,view,sql,row_count}], model, refused }
export const askChat = async ({ message, history, sessionId }) =>
  (await api.post('/chat', { message, history, sessionId })).data;

export const getSuggestions = async () => (await api.get('/chat/suggestions')).data;

// ผู้ใช้กดยืนยัน/ยกเลิกคำขอที่ AI เตรียมไว้ (ต้องล็อกอิน) | confirm คืน { booking_code, status, title }
export const confirmChatAction = async (actionId) => (await api.post(`/chat/actions/${actionId}/confirm`)).data;
export const cancelChatAction = async (actionId) => (await api.post(`/chat/actions/${actionId}/cancel`)).data;
