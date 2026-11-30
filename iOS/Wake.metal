// Animation d'ouverture : l'icône prend vie. On part de l'image de l'icône (Splash) et de son fond sans sillage
// (SplashBack, voir Design/MakeIcon.swift) : la différence des deux, ce sont les filaments lumineux du sillage.
// Ils sont d'abord presque éteints ; la lumière s'allume à la pointe, court le long des filaments, puis des ondes
// de lumière continuent d'y glisser, comme l'eau qui file derrière un bateau.
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// `size` : taille de l'image à l'écran, en points ; `time` : secondes depuis le début ; `back` : le fond sans sillage.
[[ stitchable ]] half4 wake(float2 position, half4 color, float2 size, float time, texture2d<half> back) {
    constexpr sampler linear(address::clamp_to_edge, filter::linear);
    // Couleur de l'écran de lancement (LaunchBackground) : l'image s'y fond sur ses bords.
    const float3 launch = float3(0.003, 0.007, 0.096);
    // La pointe du sillage dans l'image.
    const float2 apex = float2(0.885, 0.181);

    float2 uv = position / size;
    float3 full = float3(color.rgb);
    float3 water = float3(back.sample(linear, uv).rgb);
    float3 light = max(full - water, 0.0);

    float d = distance(uv, apex);
    // Le front d'allumage part de la pointe.
    float front = max(time - 0.15, 0.0) * 0.85;
    float lit = 1.0 - smoothstep(front - 0.25, front, d);
    float flash = exp(-pow((d - front) / 0.07, 2.0)) * 1.6 * (1.0 - smoothstep(0.9, 1.3, front));
    // Ensuite, des ondes de lumière glissent de la pointe vers le large.
    float flow = 0.5 * pow(0.5 + 0.5 * sin(d * 15.0 - time * 4.2), 3.0);
    float gain = mix(0.15, 1.0 + flow, lit) + flash;
    float3 c = water * (0.8 + 0.2 * lit) + light * gain;

    // Une fois l'icône agrandie, ses bords se fondent dans le noir-bleu de l'écran.
    float feather = smoothstep(0.3, 1.0, time);
    float margin = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
    c = mix(launch, c, mix(1.0, smoothstep(0.0, 0.2, margin), feather));
    return half4(half3(saturate(c)) * color.a, color.a);
}
