#language slang 2026
import kitty_custom_shader_types;

public float4 fragment_main(float4 color, KittyTextures t, KittyCustomShaderData d) {
    // Codex paints sent prompts #f9f9f9 on white. The editable prompt is #f4f4f4.
    if (d.active_window_alternate_screen < 0.5 || any(d.active_window_background.rgb < 0.999))
        return color;

    // Kitty samples linear RGB. Match the opaque fill within one half sRGB step.
    if (color.a < 0.999 || any(abs(color.rgb - 0.947307) > 0.004))
        return color;

    // The translucent margin marks the left edge, even in a split Herdr pane.
    float2 offset = float2(4.0 / d.viewport_size_pixels.x, 0);
    bool edge = t.backbuffer.Sample(t.pos - offset).a < 0.99;
    float3 blue = float3(0.039546, 0.177888, 0.783538);  // #3875e5
    float3 fill = float3(0.672443, 0.791298, 1.0);      // #d6e6ff
    return float4(edge ? blue : fill, color.a);
}
