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
