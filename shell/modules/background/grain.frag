#version 440
// Per-pixel grey noise with alpha `amplitude`, premultiplied, to break up gradient banding.
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;
    float amplitude;
};

void main() {
    vec2 pixel = floor(qt_TexCoord0 * size);
    float noise = fract(sin(dot(pixel, vec2(12.9898, 78.233))) * 43758.5453);
    float alpha = amplitude * qt_Opacity;
    fragColor = vec4(vec3(noise) * alpha, alpha);
}
