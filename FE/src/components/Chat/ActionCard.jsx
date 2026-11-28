import { Link } from 'react-router';
import { CheckCircle2, Wrench, XCircle } from 'lucide-react';

const focusRing = 'focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-indigo-600';

// การ์ดให้ผู้ใช้ตรวจและกดยืนยันคำขอที่ AI เตรียมไว้ (ตอนนี้รองรับ "แจ้งซ่อม")
// เนื้อหาในการ์ดมาจากเซิร์ฟเวอร์ กดยืนยันแล้วระบบสร้างรายการตามนี้เท่านั้น
export default function ActionCard({ action, state, onConfirm, onCancel }) {
  if (!action) return null;
  const { summary } = action;
  const status = state?.status ?? 'pending';
  const working = status === 'working';

  return (
    <section aria-label="ตรวจสอบคำขอแจ้งซ่อม" className="mt-2 rounded-xl border border-indigo-200 bg-indigo-50/60 p-3 text-sm text-slate-800">
      <h3 className="flex items-center gap-1.5 font-semibold text-indigo-900">
        <Wrench className="h-4 w-4" aria-hidden="true" />
        คำขอแจ้งซ่อม (ยังไม่ได้ส่ง)
      </h3>
      <dl className="mt-2 space-y-1">
        {summary.resource && (<div><dt className="inline font-medium">ทรัพยากร: </dt><dd className="inline">{summary.resource}</dd></div>)}
        {summary.location && (<div><dt className="inline font-medium">สถานที่: </dt><dd className="inline">{summary.location}</dd></div>)}
        <div><dt className="inline font-medium">หัวข้อ: </dt><dd className="inline">{summary.title}</dd></div>
        <div><dt className="inline font-medium">อาการ: </dt><dd className="inline wrap-break-word whitespace-pre-wrap">{summary.description}</dd></div>
      </dl>

      {status === 'done' && (
        <p role="status" className="mt-3 flex flex-wrap items-center gap-1.5 text-emerald-800">
          <CheckCircle2 className="h-4 w-4" aria-hidden="true" />
          แจ้งซ่อมเรียบร้อย เลขที่ <strong>{state.result?.booking_code}</strong>
          <Link to="/maintenance" className={`ml-1 underline ${focusRing}`}>ดูสถานะที่หน้าแจ้งซ่อม</Link>
        </p>
      )}
      {status === 'cancelled' && (
        <p role="status" className="mt-3 flex items-center gap-1.5 text-slate-700">
          <XCircle className="h-4 w-4" aria-hidden="true" />
          ยกเลิกคำขอแล้ว
        </p>
      )}
      {state?.error && status !== 'done' && (
        <p role="alert" className="mt-3 rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-red-800">{state.error}</p>
      )}

      {(status === 'pending' || status === 'working') && (
        <div className="mt-3 flex gap-2">
          <button
            type="button"
            onClick={onConfirm}
            disabled={working}
            className={`rounded-lg bg-indigo-700 px-3 py-1.5 text-xs font-medium text-white hover:bg-indigo-800 disabled:cursor-not-allowed disabled:opacity-60 ${focusRing}`}
          >
            {working ? 'กำลังดำเนินการ…' : 'ยืนยันแจ้งซ่อม'}
          </button>
          <button
            type="button"
            onClick={onCancel}
            disabled={working}
            className={`rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-xs font-medium text-slate-800 hover:bg-slate-100 disabled:opacity-60 ${focusRing}`}
          >
            ยกเลิก
          </button>
        </div>
      )}
      {(status === 'pending' || status === 'working') && (
        <p className="mt-2 text-xs text-slate-600">คำขอนี้หมดอายุใน 10 นาที | แนบรูปภาพเพิ่มได้ที่หน้า "แจ้งซ่อม"</p>
      )}
    </section>
  );
}
