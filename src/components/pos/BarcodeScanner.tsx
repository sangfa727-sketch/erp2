'use client'
import { useEffect, useRef, useState } from 'react'
import { Camera, Plug } from 'lucide-react'

interface BarcodeScannerProps {
  onScan: (barcode: string) => void
  onClose: () => void
}

export default function BarcodeScanner({ onScan, onClose }: BarcodeScannerProps) {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose() }
    document.addEventListener('keydown', onKey)
    return () => document.removeEventListener('keydown', onKey)
  }, [onClose])

  const videoRef = useRef<HTMLVideoElement>(null)
  const [mode, setMode] = useState<'usb' | 'camera'>('usb')
  const [usbInput, setUsbInput] = useState('')
  const [scanning, setScanning] = useState(false)
  const [error, setError] = useState('')
  const streamRef = useRef<MediaStream | null>(null)
  const scannerRef = useRef<any>(null)

  // USB scanner — rapid keypress detection
  useEffect(() => {
    if (mode !== 'usb') return
    let buffer = ''
    let timer: NodeJS.Timeout

    const handleKey = (e: KeyboardEvent) => {
      if (e.key === 'Enter') {
        if (buffer.length > 3) {
          onScan(buffer)
          buffer = ''
        }
        return
      }
      if (e.key.length === 1) {
        buffer += e.key
        clearTimeout(timer)
        timer = setTimeout(() => { buffer = '' }, 100)
      }
    }

    window.addEventListener('keydown', handleKey)
    return () => { window.removeEventListener('keydown', handleKey); clearTimeout(timer) }
  }, [mode, onScan])

  // Camera scanner
  useEffect(() => {
    if (mode !== 'camera') return
    let active = true

    const startCamera = async () => {
      try {
        setScanning(true)
        setError('')
        const stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment' } })
        streamRef.current = stream
        if (videoRef.current && active) videoRef.current.srcObject = stream

        // Dynamic import zxing
        const { BrowserMultiFormatReader } = await import('@zxing/browser')
        const reader = new BrowserMultiFormatReader()
        scannerRef.current = reader

        if (videoRef.current && active) {
          reader.decodeFromVideoElement(videoRef.current, (result, err) => {
            if (result && active) {
              onScan(result.getText())
              active = false
            }
          })
        }
      } catch (e: any) {
        setError('Camera မရနိုင်ပါ: ' + e.message)
        setScanning(false)
      }
    }
    startCamera()

    return () => {
      active = false
      streamRef.current?.getTracks().forEach(t => t.stop())
    }
  }, [mode])

  const handleManualInput = (e: React.FormEvent) => {
    e.preventDefault()
    if (usbInput.trim()) { onScan(usbInput.trim()); setUsbInput('') }
  }

  return (
    <div className="fixed inset-0 bg-black bg-opacity-70 flex items-center justify-center z-[60] p-4">
      <div className="rounded-2xl p-5 w-full max-w-sm shadow-2xl bg-surface-1 text-ink"
       >

        <div className="flex items-center justify-between mb-4">
          <h3 className="font-bold text-base"><Camera className="inline w-4 h-4 mr-1.5 align-[-2px]" />Barcode Scanner</h3>
          <button onClick={() => { streamRef.current?.getTracks().forEach(t => t.stop()); onClose() }} aria-label="Close"
            className="min-h-11 min-w-11 rounded-full flex items-center justify-center text-sm bg-canvas hover:bg-surface-2 active:scale-95"
           >✕</button>
        </div>

        {/* Mode toggle */}
        <div className="grid grid-cols-2 gap-2 mb-4">
          {(['usb','camera'] as const).map(m => (
            <button key={m} onClick={() => { setMode(m); setError('') }}
              className={`py-2.5 rounded-xl text-sm font-medium transition-all min-h-11 border border-line ${mode === m ? 'bg-primary text-white' : 'bg-canvas text-ink-secondary'}`}>
              {m === 'usb' ? <><Plug className="inline w-4 h-4 mr-1" />USB Scanner</> : <><Camera className="inline w-4 h-4 mr-1" />Camera</>}
            </button>
          ))}
        </div>

        {mode === 'usb' && (
          <div>
            <div className="p-4 rounded-xl mb-4 text-center bg-info-bg border border-info-border"
             >
              <Plug className="w-8 h-8 mx-auto mb-2 text-info" />
              <p className="text-sm font-medium text-info">USB Scanner ချိတ်ဆက်ပြီး Barcode ဖတ်ပါ</p>
              <p className="text-xs mt-1 text-info">Keyboard input အလိုအလျောက် detect လုပ်မည်</p>
            </div>
            <form onSubmit={handleManualInput}>
              <label className="block text-xs font-medium mb-1 text-ink-secondary"
               >သို့မဟုတ် ကိုယ်တိုင် ရိုက်ထည့်ပါ</label>
              <div className="flex gap-2">
                <input type="text" value={usbInput} onChange={e => setUsbInput(e.target.value)}
                  placeholder="Barcode နံပါတ်..."
                  className="flex-1 p-2.5 rounded-xl text-sm outline-none bg-canvas border border-line text-ink"
                  />
                <button type="submit"
                  className="px-4 py-2.5 rounded-xl text-sm font-medium text-white bg-[var(--color-primary)]"
                 >ရှာ</button>
              </div>
            </form>
          </div>
        )}

        {mode === 'camera' && (
          <div>
            {error ? (
              <div className="p-4 rounded-xl text-center text-sm bg-danger-bg text-danger"
               >
                {error}
              </div>
            ) : (
              <div className="relative rounded-xl overflow-hidden bg-black aspect-square max-h-60"
               >
                <video ref={videoRef} autoPlay playsInline muted
                  className="w-full h-full object-cover" />
                {scanning && (
                  <div className="absolute inset-0 flex items-center justify-center">
                    <div className="w-48 h-48 border-2 border-green-400 rounded-lg opacity-70" />
                  </div>
                )}
              </div>
            )}
            {scanning && !error && (
              <p className="text-xs text-center mt-2 text-ink-secondary">
                Barcode ကို frame အတွင်း ထားပါ...
              </p>
            )}
          </div>
        )}
      </div>
    </div>
  )
}
