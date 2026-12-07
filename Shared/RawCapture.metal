#include <metal_stdlib>
using namespace metal;

struct Vertex {
    float4 position [[position]];
    float2 uv;
};

vertex Vertex captureVertex(uint id [[vertex_id]], constant float2 &size [[buffer(0)]])
{
    const float2 position = float2(id & 1, id >> 1);
    // The UVC RGB24 payload stores the bottom scanline first.
    return {float4((position * 2 - 1) * size, 0, 1), position};
}

fragment float4 captureFragment(Vertex input [[stage_in]], const device uchar *pixels [[buffer(0)]])
{
    const uint2 point = min(uint2(input.uv * float2(1920, 1080)), uint2(1919, 1079));
    const uint offset = (point.y * 1920 + point.x) * 3;
    // MEDIASUBTYPE_RGB24 stores the least significant color component first.
    return float4(float3(pixels[offset + 2], pixels[offset + 1], pixels[offset]) / 255.0, 1.0);
}

// SMPTE ST 2084 maps PQ values to absolute light. One EDR unit is 100 cd/m².
static float3 pqToExtendedLinear(float3 signal)
{
    const float m1 = 2610.0 / 16384.0;
    const float m2 = 2523.0 / 32.0;
    const float c1 = 3424.0 / 4096.0;
    const float c2 = 2413.0 / 128.0;
    const float c3 = 2392.0 / 128.0;
    const float3 p = pow(saturate(signal), 1.0 / m2);
    return 100.0 * pow(max(p - c1, 0.0) / (c2 - c3 * p), 1.0 / m1);
}

fragment float4 capturePQFragment(Vertex input [[stage_in]], const device ushort *pixels [[buffer(0)]])
{
    const uint width = 1920;
    const uint height = 1080;
    const float2 uv = float2(input.uv.x, 1.0 - input.uv.y);
    const uint2 point = min(uint2(uv * float2(width, height)), uint2(width - 1, height - 1));
    const uint chroma = width * height + (point.y / 2) * width + (point.x & ~1u);
    const float y = (float(pixels[point.y * width + point.x] >> 6) - 64.0) / 876.0;
    const float cb = (float(pixels[chroma] >> 6) - 512.0) / 896.0;
    const float cr = (float(pixels[chroma + 1] >> 6) - 512.0) / 896.0;
    const float3 pq = float3(y + 1.4746 * cr, y - 0.164553 * cb - 0.571353 * cr, y + 1.8814 * cb);
    return float4(pqToExtendedLinear(pq), 1.0);
}
