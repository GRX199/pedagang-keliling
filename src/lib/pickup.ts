import type { Order, OrderProgressAction } from '../types/domain.types'

export const PICKUP_FLOW = 'pickup_v1'
export const PICKUP_STATUSES = ['pending', 'accepted', 'ready', 'completed']
export const PICKUP_LABELS: Record<string, string> = {
  pending: 'Menunggu persetujuan',
  accepted: 'Disetujui',
  ready: 'Siap diambil',
  completed: 'Selesai',
  rejected: 'Ditolak',
  cancelled: 'Dibatalkan',
}
export const MOBILITY_OPTIONS = [
  { value: 'walking', label: 'Jalan kaki / pikulan' },
  { value: 'pushcart', label: 'Gerobak dorong' },
  { value: 'bicycle', label: 'Sepeda' },
  { value: 'motor_vehicle', label: 'Kendaraan bermotor' },
]

export function getPickupLimitMeters(
  mobility: string | null | undefined,
  serviceRadiusKm: number | null | undefined,
) {
  const limit = mobility === 'bicycle' ? 1000 : mobility === 'motor_vehicle' ? 2000 : 500
  return serviceRadiusKm && serviceRadiusKm > 0 ? Math.min(limit, Math.round(serviceRadiusKm * 1000)) : limit
}

export const isPickupOrder = (
  order: Partial<Pick<Order, 'service_flow'>> | null | undefined,
) => order?.service_flow === PICKUP_FLOW
export const formatMobility = (value: unknown) =>
  MOBILITY_OPTIONS.find((item) => item.value === value)?.label ||
  'Mobilitas belum diisi'
export const pickupStatusLabel = (
  order: Partial<Pick<Order, 'status'>> | null | undefined,
) => PICKUP_LABELS[order?.status || ''] || order?.status || ''

export function pickupActions(
  order: Partial<Order>,
): OrderProgressAction[] {
  if (order.status === 'pending')
    return [
      { value: 'accepted', label: 'Terima pesanan', tone: 'primary' },
      { value: 'rejected', label: 'Tolak', tone: 'danger' },
    ]
  const actions: OrderProgressAction[] = []
  if (order.status === 'accepted')
    actions.push({ value: 'ready', label: 'Barang siap diambil', tone: 'primary' })
  if (
    order.pickup_limits_applied &&
    order.pickup_window_ends_at &&
    Date.parse(order.pickup_window_ends_at) <= Date.now() &&
    (order.status === 'accepted' || order.status === 'ready') &&
    order.payment_method === 'cod' &&
    order.payment_status === 'unpaid'
  ) {
    actions.push({ value: 'cancelled', label: 'Akhiri pengambilan', tone: 'danger' })
  }
  // Final handover uses the merchant confirmation RPC, never a direct status update.
  return actions
}

export function validatePickupRequest({
  method,
  point,
  collector,
  courierConsent,
}: {
  method: string
  point: string
  collector: string
  courierConsent: boolean
}) {
  if (!['self_pickup', 'customer_courier'].includes(method))
    return 'Pilih cara pengambilan.'
  if (!String(point || '').trim())
    return 'Isi usulan titik pengambilan yang sesuai rute pedagang.'
  if (!String(collector || '').trim())
    return 'Isi nama pelanggan yang mengatur pengambilan.'
  if (method === 'customer_courier' && !courierConsent)
    return 'Setujui pengaturan dan biaya kurir di luar Kelilingku.'
  return ''
}
