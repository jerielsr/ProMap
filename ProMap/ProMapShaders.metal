#include <metal_stdlib>
using namespace metal;

struct MapVertex {
    float4 position [[position]];
    float2 uv;
};

vertex MapVertex map_vertex(uint vertexID [[vertex_id]]) {
    const float2 positions[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    const float2 coordinates[3] = { float2(0.0, 1.0), float2(2.0, 1.0), float2(0.0, -1.0) };
    MapVertex output;
    output.position = float4(positions[vertexID], 0.0, 1.0);
    output.uv = coordinates[vertexID];
    return output;
}

float polygonCoverage(float2 point, int offset, constant float *u) {
    int count = int(u[offset]);
    if (count < 3) return 1.0;
    bool needsDistance = u[offset + 3] > 0.0 || abs(u[offset + 5]) > 0.000001;
    bool inside = false;
    float minimumDistance = 1000.0;
    float2 previous = float2(u[offset + 6 + (count - 1) * 2], u[offset + 7 + (count - 1) * 2]);
    for (int index = 0; index < count; ++index) {
        float2 current = float2(u[offset + 6 + index * 2], u[offset + 7 + index * 2]);
        bool crosses = ((current.y > point.y) != (previous.y > point.y)) &&
            (point.x < (previous.x - current.x) * (point.y - current.y) /
                ((previous.y - current.y) + 0.0000001) + current.x);
        if (crosses) inside = !inside;
        if (needsDistance) {
            float2 segment = previous - current;
            float lengthSquared = max(dot(segment, segment), 0.0000001);
            float along = clamp(dot(point - current, segment) / lengthSquared, 0.0, 1.0);
            minimumDistance = min(minimumDistance, distance(point, current + segment * along));
        }
        previous = current;
    }
    float coverage = inside ? 1.0 : 0.0;
    if (needsDistance) {
        float feather = max(u[offset + 3], 0.00001);
        float signedDistance = (inside ? minimumDistance : -minimumDistance) + u[offset + 5];
        coverage = u[offset + 3] > 0.0
            ? smoothstep(-feather, feather, signedDistance)
            : (signedDistance >= 0.0 ? 1.0 : 0.0);
    }
    if (u[offset + 2] > 0.5) coverage = 1.0 - coverage;
    return coverage;
}

float maskGroupCoverage(float2 point, int count, int start, constant float *u) {
    float subtractCoverage = 1.0;
    float includeCoverage = 0.0;
    bool hasInclude = false;
    for (int index = 0; index < count; ++index) {
        int offset = start + index * 38;
        float coverage = polygonCoverage(point, offset, u);
        int operation = int(u[offset + 1]);
        if (operation == 1) {
            subtractCoverage *= 1.0 - coverage * clamp(u[offset + 4], 0.0, 1.0);
        } else if (operation == 2) {
            float softened = mix(1.0, coverage, clamp(u[offset + 4], 0.0, 1.0));
            includeCoverage = hasInclude ? includeCoverage * softened : softened;
            hasInclude = true;
        } else {
            float softened = mix(1.0, coverage, clamp(u[offset + 4], 0.0, 1.0));
            includeCoverage = hasInclude ? max(includeCoverage, softened) : softened;
            hasInclude = true;
        }
    }
    return subtractCoverage * (hasInclude ? includeCoverage : 1.0);
}

float3 calibrationColor(float2 uv, int pattern, float outlineBrightness, float outlineThickness) {
    if (pattern == 1) return float3(1.0);
    if (pattern == 2) {
        if (uv.x < 0.3333) return float3(1.0, 0.0, 0.0);
        if (uv.x < 0.6666) return float3(0.0, 1.0, 0.0);
        return float3(0.0, 0.0, 1.0);
    }
    if (pattern == 3) {
        float2 cell = floor(uv * float2(12.0, 8.0));
        float value = fmod(cell.x + cell.y, 2.0) < 1.0 ? 0.9 : 0.15;
        return float3(value);
    }
    if (pattern == 4) {
        float2 local = fract(uv * 10.0);
        float line = (local.x < 0.025 || local.y < 0.025) ? 1.0 : 0.0;
        float3 background = float3(0.035, 0.08, 0.1);
        return mix(background, float3(0.15, 0.85, 0.95), line);
    }
    if (pattern == 5) {
        float edge = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
        float line = edge < outlineThickness ? 1.0 : 0.0;
        return mix(float3(0.0), float3(1.0, 0.8, 0.05) * outlineBrightness, line);
    }
    if (pattern == 6) {
        int band = min(int(uv.x * 8.0), 7);
        float level = float(band) / 255.0 * 8.0;
        return float3(level);
    }
    if (pattern == 7) {
        float2 quadrant = floor(uv * 2.0);
        float index = quadrant.x + quadrant.y * 2.0;
        if (index < 0.5) return float3(0.9, 0.08, 0.06);
        if (index < 1.5) return float3(0.08, 0.75, 0.18);
        if (index < 2.5) return float3(0.08, 0.25, 0.95);
        return float3(0.9, 0.9, 0.9);
    }
    return float3(0.0);
}

float3 correctColor(float3 rgb, int start, constant float *u) {
    if (u[start] == 1.0 && u[start + 1] == 1.0 && u[start + 2] == 1.0 && u[start + 3] == 0.0) {
        return rgb;
    }
    float luminance = dot(rgb, float3(0.2126, 0.7152, 0.0722));
    rgb = mix(float3(luminance), rgb, clamp(u[start + 1], 0.0, 2.0));
    rgb = (rgb - 0.5) * clamp(u[start], 0.5, 1.5) + 0.5;
    rgb = pow(max(rgb, float3(0.0)), float3(1.0 / max(u[start + 2], 0.05)));
    float temperature = clamp(u[start + 3], -1.0, 1.0) * 0.08;
    rgb += float3(temperature, 0.0, -temperature);
    return clamp(rgb, 0.0, 1.0);
}

fragment float4 map_fragment(MapVertex input [[stage_in]],
                             texture2d<float> source [[texture(0)]],
                             texture2d<float> alphaMask [[texture(1)]],
                             texture2d<float> previousSource [[texture(2)]],
                             sampler sourceSampler [[sampler(0)]],
                             constant float *u [[buffer(0)]]) {
    float2 outputUV = input.uv;
    int colorCorrectionStart = 16 + 48 * 38;
    int backgroundStart = colorCorrectionStart + 4;
    int transitionStart = colorCorrectionStart + 8;
    int calibrationStart = transitionStart + 12;
    float denominator = u[6] * outputUV.x + u[7] * outputUV.y + u[8];
    if (abs(denominator) < 0.000001) discard_fragment();
    float2 sourceUV = float2(
        (u[0] * outputUV.x + u[1] * outputUV.y + u[2]) / denominator,
        (u[3] * outputUV.x + u[4] * outputUV.y + u[5]) / denominator
    );
    if (any(sourceUV < float2(0.0)) || any(sourceUV > float2(1.0))) discard_fragment();

    float alpha = maskGroupCoverage(sourceUV, int(u[11]), 16, u);
    alpha *= maskGroupCoverage(outputUV, int(u[12]), 16 + 8 * 38, u);
    if (u[15] > 0.5) {
        float4 maskColor = alphaMask.sample(sourceSampler, sourceUV);
        if (u[calibrationStart + 6] < 0.5) maskColor.a = 1.0;
        float maskValue = u[15] > 1.5 ? dot(maskColor.rgb, float3(0.2126, 0.7152, 0.0722)) : maskColor.a;
        alpha *= clamp(maskValue, 0.0, 1.0);
    }
    int exclusionStart = 16 + 16 * 38;
    for (int index = 0; index < int(u[13]); ++index) {
        int offset = exclusionStart + index * 38;
        float exclusion = polygonCoverage(outputUV, offset, u);
        alpha *= 1.0 - exclusion * clamp(u[offset + 4], 0.0, 1.0);
    }
    if (alpha <= 0.001) discard_fragment();

    int pattern = int(u[10]);
    float outlineBrightness = u[calibrationStart + 2];
    float outlineThickness = u[calibrationStart + 3];
    int transitionStyle = int(u[transitionStart]);
    float transitionProgress = clamp(u[transitionStart + 1], 0.0, 1.0);
    if (transitionStyle == 4) {
        int direction = int(u[transitionStart + 2]);
        float wipePosition = direction == 0 ? outputUV.x
            : direction == 1 ? 1.0 - outputUV.x
            : direction == 2 ? 1.0 - outputUV.y : outputUV.y;
        if (wipePosition > transitionProgress) discard_fragment();
    }

    float4 color = source.sample(sourceSampler, sourceUV);
    if (u[calibrationStart + 4] < 0.5) color.a = 1.0;
    if (pattern != 0) {
        color = float4(calibrationColor(sourceUV, pattern, outlineBrightness, outlineThickness), 1.0);
    } else if (u[14] > 0.5) {
        color = float4(u[backgroundStart], u[backgroundStart + 1],
                       u[backgroundStart + 2], u[backgroundStart + 3]);
    }
    float3 correctedCurrent = correctColor(color.rgb, colorCorrectionStart, u);
    bool flashSurface = u[calibrationStart] > 0.5;
    float flashLevel = u[calibrationStart + 1] > 0.5 ? 1.0 : 0.0;
    if (flashSurface) {
        correctedCurrent = float3(flashLevel);
        color.a = 1.0;
    }

    if (transitionStyle == 1) {
        float4 previousColor = previousSource.sample(sourceSampler, sourceUV);
        if (u[calibrationStart + 5] < 0.5) previousColor.a = 1.0;
        if (pattern != 0) {
            previousColor = float4(calibrationColor(sourceUV, pattern, outlineBrightness, outlineThickness), 1.0);
        } else if (u[transitionStart + 11] > 0.5) {
            previousColor = float4(u[backgroundStart], u[backgroundStart + 1],
                                   u[backgroundStart + 2], u[backgroundStart + 3]);
        }
        float3 correctedPrevious = correctColor(previousColor.rgb, colorCorrectionStart, u);
        if (flashSurface) {
            correctedPrevious = float3(flashLevel);
            previousColor.a = 1.0;
        }
        float currentWeight = transitionProgress * clamp(u[transitionStart + 8], 0.0, 1.0)
            * clamp(u[transitionStart + 7], 0.0, 1.0) * clamp(color.a, 0.0, 1.0);
        float previousWeight = (1.0 - transitionProgress) * clamp(u[transitionStart + 10], 0.0, 1.0)
            * clamp(u[transitionStart + 9], 0.0, 1.0) * clamp(previousColor.a, 0.0, 1.0);
        float totalWeight = currentWeight + previousWeight;
        if (totalWeight <= 0.001) discard_fragment();
        float3 mixed = (correctedCurrent * currentWeight + correctedPrevious * previousWeight) / totalWeight;
        color = float4(mixed, alpha * clamp(u[9], 0.0, 1.0) * totalWeight);
        return color;
    }

    color.rgb = correctedCurrent;
    if (transitionStyle == 3) {
        float3 dipColor = float3(u[transitionStart + 3], u[transitionStart + 4], u[transitionStart + 5]);
        color.rgb = mix(color.rgb, dipColor, clamp(u[transitionStart + 6], 0.0, 1.0));
    }
    if (u[transitionStart + 8] < 0.5) discard_fragment();
    color.a *= alpha * clamp(u[9], 0.0, 1.0)
        * clamp(u[transitionStart + 7], 0.0, 1.0);
    return color;
}
