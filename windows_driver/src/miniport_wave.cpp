/*++
  WaveRT miniport rút gọn — khi Audio Engine đẩy PCM render, ghi vào ring buffer.
  Build trong project WDK/PortCls (C++). Đây là khung tích hợp; bản production
  khuyến nghị dùng SYSVAD + overlay (sysvad_overlay + scripts/fetch_and_patch.ps1).
--*/

#include "common.h"

// PortCls miniports chuẩn dùng C++ COM. File này cung cấp điểm gắn PCM:
// gọi SoundsOnRenderPcm từ CMiniportWaveRTStream::ReadBytes (render pin).

extern "C" VOID
SoundsWavePushPcm(
    _In_reads_bytes_(Length) const VOID* Buffer,
    _In_ SIZE_T Length,
    _In_ BOOLEAN StreamActive
    )
{
    SoundsOnRenderPcm(Buffer, Length, StreamActive);
}
