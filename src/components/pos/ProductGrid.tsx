'use client'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { useI18n } from '@/lib/i18n'
import { Camera, Package } from 'lucide-react'
import BarcodeScanner from './BarcodeScanner'
import { getCompanyId } from '@/lib/getCompanyId'

interface Product {
  id: string; name: string; stock_qty: number
  selling_price: number; base_cost: number; sku?: string
}
interface ProductSearchResult { products: Product[]; total_count: number }

const PAGE_SIZE = 50

export default function ProductGrid({ onAddToCart }: { onAddToCart: (p: any) => void }) {
  const { t } = useI18n()
  const [searchTerm, setSearchTerm] = useState('')
  const [products, setProducts] = useState<Product[]>([])
  const [totalCount, setTotalCount] = useState(0)
  const [loading, setLoading] = useState(true)
  const [loadingMore, setLoadingMore] = useState(false)
  const [error, setError] = useState('')
  const [showScanner, setShowScanner] = useState(false)
  const [scanMessage, setScanMessage] = useState('')
  const requestSequence = useRef(0)
  const scanSequence = useRef(0)
  const supabase = useMemo(() => createClient(), [])

  const fetchProducts = useCallback(async (term: string, page: number, append: boolean, exactMatch = false) => {
    const request = ++requestSequence.current
    if (append) setLoadingMore(true)
    else setLoading(true)
    setError('')
    try {
      const cid = await getCompanyId()
      if (!cid) throw new Error('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပါ။')
      const { data, error: queryError } = await supabase.rpc('rpc_pos_products_search_v1', {
        p_company_id: cid,
        p_search: term.trim(),
        p_page: page,
        p_page_size: PAGE_SIZE,
        p_exact_match: exactMatch,
      })
      if (queryError) throw queryError
      const confirmedCompanyId = await getCompanyId()
      if (confirmedCompanyId !== cid) throw new Error('Active company changed during POS product refresh')
      if (request !== requestSequence.current) return
      const result = data as ProductSearchResult
      const rows = Array.isArray(result?.products) ? result.products : []
      setProducts(current => append ? [...current, ...rows] : rows)
      setTotalCount(Number(result?.total_count || 0))
    } catch (cause) {
      if (request !== requestSequence.current) return
      console.error('[POS ProductGrid] load failed:', cause)
      // Preserve already-loaded rows when only a later page fails.
      if (!append) {
        setProducts([])
        setTotalCount(0)
      }
      setError(cause instanceof Error ? cause.message : 'ကုန်ပစ္စည်းစာရင်း ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      if (request === requestSequence.current) {
        setLoading(false)
        setLoadingMore(false)
      }
    }
  }, [supabase])

  useEffect(() => {
    const timer = window.setTimeout(() => { void fetchProducts(searchTerm, 1, false) }, 250)
    return () => window.clearTimeout(timer)
  }, [fetchProducts, searchTerm])

  const handleSearchChange = (value: string) => {
    // Invalidate in-flight requests immediately, not after the debounce delay.
    requestSequence.current += 1
    setSearchTerm(value)
    setProducts([])
    setTotalCount(0)
    setLoading(true)
    setLoadingMore(false)
    setError('')
    setScanMessage('')
  }

  const handleBarcodeScan = async (barcode: string) => {
    const scanRequest = ++scanSequence.current
    setShowScanner(false)
    setScanMessage('')
    const searchValue = barcode.trim()
    if (!searchValue) return
    try {
      const cid = await getCompanyId()
      if (!cid) throw new Error('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပါ။')
      const { data, error: queryError } = await supabase.rpc('rpc_pos_products_search_v1', {
        p_company_id: cid,
        p_search: searchValue,
        p_page: 1,
        p_page_size: 100,
        p_exact_match: true,
      })
      if (queryError) throw queryError
      const confirmedCompanyId = await getCompanyId()
      if (confirmedCompanyId !== cid) throw new Error('Active company changed during barcode lookup')
      if (scanRequest !== scanSequence.current) return
      const result = data as ProductSearchResult
      const found = (Array.isArray(result?.products) ? result.products : []).find(p =>
        p.sku?.toLowerCase() === searchValue.toLowerCase()
        || p.name.toLowerCase() === searchValue.toLowerCase()
      )
      if (found) {
        if (Number(found.stock_qty) > 0) onAddToCart({ ...found, cost_price: found.base_cost })
        else setScanMessage('ဤပစ္စည်း ကုန်လက်ကျန် မရှိပါ။')
      } else {
        handleSearchChange(searchValue)
        setScanMessage('Barcode/SKU နှင့် ကိုက်ညီသော ပစ္စည်း မတွေ့ပါ။')
      }
    } catch (cause) {
      if (scanRequest !== scanSequence.current) return
      console.error('[POS ProductGrid] barcode lookup failed:', cause)
      setScanMessage(cause instanceof Error ? cause.message : 'Barcode ရှာဖွေမှု မအောင်မြင်ပါ။ ထပ်မံကြိုးစားပါ။')
    }
  }

  const hasMore = products.length < totalCount

  return (
    <div className="p-3 md:p-4 h-full flex flex-col">
      <div className="pos-task-bar sticky top-0 z-10 flex gap-2 p-2 mb-3">
        <input
          type="text"
          placeholder={t.product_search}
          value={searchTerm}
          onChange={e => handleSearchChange(e.target.value)}
          className="pos-search flex-1 px-3 outline-none text-sm" autoComplete="off" inputMode="search"
        />
        <button
          onClick={() => setShowScanner(true)}
          title="Barcode Scanner"
          className="pos-scan material-control px-3 font-medium text-white transition-all active:scale-95 bg-[var(--color-primary)] min-w-11"
        >
          <Camera className="w-5 h-5 mx-auto" />
        </button>
      </div>

      {error && <p role="alert" className="text-danger text-sm mb-2">{error}</p>}
      {scanMessage && <p role="status" className="text-sm mb-2 text-ink-secondary">{scanMessage}</p>}

      {loading ? (
        <div className="grid grid-cols-2 md:grid-cols-3 gap-3 flex-1">
          {[...Array(6)].map((_, i) => (
            <div key={i} className="h-36 rounded-xl animate-pulse bg-[color:var(--color-border)]" />
          ))}
        </div>
      ) : products.length === 0 ? (
        <div className="flex-1 flex items-center justify-center">
          <div className="text-center">
            <Package className="w-10 h-10 mx-auto mb-2 text-ink-muted opacity-30" />
            <p className="text-sm text-ink-secondary">{t.no_data}</p>
          </div>
        </div>
      ) : (
        <>
          <div className="pos-product-grid grid gap-2.5 overflow-y-auto flex-1 content-start">
            {products.map(product => (
              <button
                key={product.id}
                onClick={() => Number(product.stock_qty) > 0 && onAddToCart({ ...product, cost_price: product.base_cost })}
                disabled={Number(product.stock_qty) <= 0}
                className="pos-product-card material-control text-left flex flex-col"
              >
                <p className="font-semibold text-xs leading-tight mb-1 flex-1 line-clamp-2 text-[color:var(--text-strong)] overflow-hidden">{product.name}</p>
                <p className="font-bold text-sm text-[var(--color-primary)]">K {Number(product.selling_price).toLocaleString()}</p>
                <p className={`text-xs mt-0.5 ${Number(product.stock_qty) <= 0 ? 'pos-stock-out' : Number(product.stock_qty) <= 5 ? 'pos-stock-low' : 'pos-stock'}`}>
                  {Number(product.stock_qty) <= 0 ? t.product_out_of_stock : `${Number(product.stock_qty).toLocaleString()} ကျန်`}
                </p>
              </button>
            ))}
          </div>
          <div className="flex items-center justify-between gap-2 pt-3 text-xs text-ink-secondary">
            <span>{products.length} / {totalCount} ပစ္စည်း</span>
            {hasMore && <button type="button" onClick={() => void fetchProducts(searchTerm, Math.floor(products.length / PAGE_SIZE) + 1, true)} disabled={loadingMore} className="material-control min-h-10 px-4 rounded-lg border border-line disabled:opacity-50">{loadingMore ? 'ခဏစောင့်ပါ…' : 'နောက်ထပ် ပြမည်'}</button>}
          </div>
        </>
      )}

      {showScanner && <BarcodeScanner onScan={handleBarcodeScan} onClose={() => setShowScanner(false)} />}
    </div>
  )
}
