#include "Common/FrameBuffer.hlsli"
#include "Common/LodLandscape.hlsli"
#include "Common/Math.hlsli"
#include "Common/Random.hlsli"
#include "Common/SharedData.hlsli"
#include "Common/Skinned.hlsli"

#if defined(SOFT_BODY)
#	include "SoftBody/SoftBody.hlsli"
#endif
#if defined(RENDER_SHADOWMASK) || defined(RENDER_SHADOWMASKSPOT) || defined(RENDER_SHADOWMASKPB) || defined(RENDER_SHADOWMASKDPB)
#	define RENDER_SHADOWMASK_ANY
#endif

struct VS_INPUT
{
	float4 PositionMS: POSITION0;

#if defined(TEXTURE)
	float2 TexCoord: TEXCOORD0;
#endif

#if defined(NORMALS)
	float4 Normal: NORMAL0;
	float4 Bitangent: BINORMAL0;
#endif
#if defined(VC)
	float4 Color: COLOR0;
#endif
#if defined(SKINNED)
	float4 BoneWeights: BLENDWEIGHT0;
	float4 BoneIndices: BLENDINDICES0;
#endif
};

struct RasterOutput
{
	float4 PositionCS: SV_POSITION0;

#if !(defined(RENDER_DEPTH) && defined(RENDER_SHADOWMASK_ANY)) && SHADOWFILTER != 2
#	if (defined(ALPHA_TEST) && ((!defined(RENDER_DEPTH) && !defined(RENDER_SHADOWMAP)) || defined(RENDER_SHADOWMAP_PB))) || defined(RENDER_NORMAL) || defined(DEBUG_SHADOWSPLIT) || defined(RENDER_BASE_TEXTURE)
	float4 TexCoord0: TEXCOORD0;
#	endif

#	if defined(RENDER_NORMAL)
	float4 Normal: TEXCOORD1;
#	endif

#	if defined(RENDER_SHADOWMAP_PB)
	float3 TexCoord1: TEXCOORD2;
#	elif defined(ALPHA_TEST) && (defined(RENDER_DEPTH) || defined(RENDER_SHADOWMAP))
	float4 TexCoord1: TEXCOORD2;
#	elif defined(ADDITIONAL_ALPHA_MASK)
	float2 TexCoord1: TEXCOORD2;
#	endif

#	if defined(LOCALMAP_FOGOFWAR)
	float Alpha: TEXCOORD3;
#	endif

#	if defined(RENDER_SHADOWMASK_ANY)
	float4 PositionMS: TEXCOORD5;
#	endif

#	if defined(ALPHA_TEST) && defined(VC) && defined(RENDER_SHADOWMASK_ANY)
	float2 Alpha: TEXCOORD4;
#	elif (defined(ALPHA_TEST) && defined(VC) && !defined(TREE_ANIM)) || defined(RENDER_SHADOWMASK_ANY)
	float Alpha: TEXCOORD4;
#	endif

#	if defined(DEBUG_SHADOWSPLIT)
	float Depth: TEXCOORD2;
#	endif
#endif
};

#if defined(SOFT_BODY_UTILITY_CURVE) && defined(SKINNED) && !defined(PSHADER)
struct VS_OUTPUT : RasterOutput
{
	SoftBody::CurvePoint SoftBodyCurve;
	float3 SoftBodyWorldPosition: TEXCOORD18;
};
#else
typedef RasterOutput VS_OUTPUT;
#endif

#ifdef VSHADER
cbuffer PerTechnique : register(b0)
{
	float4 HighDetailRange : packoffset(c0);  // loaded cells center in xy, size in zw
	float2 ParabolaParam : packoffset(c1);       // inverse radius in x, y is 1 for forward hemisphere or -1 for backward hemisphere
};

cbuffer PerMaterial : register(b1)
{
	float4 TexcoordOffset : packoffset(c0);
};

cbuffer PerGeometry : register(b2)
{
	float4 ShadowFadeParam : packoffset(c0);
	row_major float4x4 World : packoffset(c1);
	float4 EyePos : packoffset(c5);
	float4 WaterParams : packoffset(c6);
	float4 TreeParams : packoffset(c7);
};

float2 SmoothSaturate(float2 value)
{
	return value * value * (3 - 2 * value);
}

#	if defined(SOFT_BODY_VS)
VS_OUTPUT main(VS_INPUT input, uint vertexID : SV_VertexID)
#	else
VS_OUTPUT main(VS_INPUT input)
#	endif
{
	VS_OUTPUT vsout;
#	if defined(SOFT_BODY_VS) && defined(SOFT_BODY_UTILITY_CURVE)
	vsout.SoftBodyCurve = (SoftBody::CurvePoint)0;
	vsout.SoftBodyWorldPosition = 0.0;
#	endif

#	if (defined(RENDER_DEPTH) && defined(RENDER_SHADOWMASK_ANY)) || SHADOWFILTER == 2
	vsout.PositionCS.xy = input.PositionMS.xy;
#		if defined(RENDER_SHADOWMASKDPB) || defined(RENDER_SHADOWMASKSPOT) || defined(RENDER_SHADOWMASKPB)
	vsout.PositionCS.z = ShadowFadeParam.z;
#		else
	vsout.PositionCS.z = HighDetailRange.x;
#		endif
	vsout.PositionCS.w = 1;
#	elif defined(STENCIL_ABOVE_WATER)
	vsout.PositionCS.y = WaterParams.x * 2 + input.PositionMS.y;
	vsout.PositionCS.xzw = input.PositionMS.xzw;
#	else

	precise float4 positionMS = float4(input.PositionMS.xyz, 1.0);
	float4 positionCS = float4(0, 0, 0, 0);

	float3 normalMS = float3(1, 1, 1);
#		if defined(NORMALS)
	normalMS = input.Normal.xyz * 2 - 1;
#		endif

#		if defined(VC) && defined(NORMALS) && defined(TREE_ANIM)
	float2 treeTmp1 = SmoothSaturate(abs(2 * frac(float2(0.1, 0.25) * (TreeParams.w * TreeParams.y * TreeParams.x) + dot(input.PositionMS.xyz, 1.0.xxx) + 0.5) - 1));
	float normalMult = (treeTmp1.x + 0.1 * treeTmp1.y) * (input.Color.w * TreeParams.z);
	positionMS.xyz += normalMS.xyz * normalMult;
#		endif

#		if defined(LOD_LANDSCAPE)
	positionMS = LodLandscape::AdjustLodLandscapeVertexPositionMS(positionMS, World, HighDetailRange);
#		endif

#		if defined(SKINNED)
	precise int4 boneIndices = 765.01.xxxx * input.BoneIndices.xyzw;

	float3x4 worldMatrix = Skinned::GetBoneTransformMatrix(Bones, boneIndices, FrameBuffer::CameraPosAdjust.xyz, input.BoneWeights);
	precise float4 positionWS = float4(mul(positionMS, transpose(worldMatrix)), 1);

#			if defined(SOFT_BODY_VS)
	// Same deformation as Lighting.hlsl, so depth and shadow passes match the lit shape
	SoftBody::Deformation softBody = SoftBody::Load(vertexID);
	positionWS.xyz += softBody.Offset;
#				if defined(SOFT_BODY_UTILITY_CURVE)
	vsout.SoftBodyCurve = SoftBody::GetCurvePoint(softBody, mul(softBody.Rotation, (float3x3)worldMatrix), FrameBuffer::CameraViewProj);
	vsout.SoftBodyWorldPosition = positionWS.xyz;
#				endif
#			endif

	positionCS = mul(FrameBuffer::CameraViewProj, positionWS);
#		else
	precise float4x4 modelViewProj = mul(FrameBuffer::CameraViewProj, World);
	positionCS = mul(modelViewProj, positionMS);
#		endif

#		if defined(RENDER_SHADOWMAP) && defined(RENDER_SHADOWMAP_CLAMPED)
	positionCS.z = max(0, positionCS.z);
#		endif

#		if defined(LOD_LANDSCAPE)
	vsout.PositionCS = LodLandscape::AdjustLodLandscapeVertexPositionCS(positionCS);
#		elif defined(RENDER_SHADOWMAP_PB)
	float3 positionCSPerspective = positionCS.xyz / positionCS.w;
	float3 shadowDirection = normalize(normalize(positionCSPerspective) + float3(0, 0, ParabolaParam.y));
	vsout.PositionCS.xy = shadowDirection.xy / shadowDirection.z;
	vsout.PositionCS.z = ParabolaParam.x * length(positionCSPerspective);
	vsout.PositionCS.w = positionCS.w;
#		else
	vsout.PositionCS = positionCS;
#		endif

#		if defined(RENDER_NORMAL)
	float3 normalVS = float3(1, 1, 1);
#			if defined(SKINNED)
#				if defined(SOFT_BODY_VS)
	float3x3 boneRSMatrix = mul(softBody.Rotation, (float3x3)worldMatrix);
#				else
	float3x3 boneRSMatrix = Skinned::GetBoneRSMatrix(Bones, boneIndices, input.BoneWeights);
#				endif
	normalMS = normalize(mul(normalMS, transpose(boneRSMatrix)));
	normalVS = mul(FrameBuffer::CameraView, float4(normalMS, 0)).xyz;
#			else
	normalVS = mul(mul(FrameBuffer::CameraView, World), float4(normalMS, 0)).xyz;
#			endif
#			if defined(RENDER_NORMAL_CLAMP)
	normalVS = max(min(normalVS, 0.1), -0.1);
#			endif
	vsout.Normal.xyz = normalVS;

#			if defined(VC)
	vsout.Normal.w = input.Color.w;
#			else
	vsout.Normal.w = 1;
#			endif

#		endif

#		if (defined(ALPHA_TEST) && ((!defined(RENDER_DEPTH) && !defined(RENDER_SHADOWMAP)) || defined(RENDER_SHADOWMAP_PB))) || defined(RENDER_NORMAL) || defined(DEBUG_SHADOWSPLIT) || defined(RENDER_BASE_TEXTURE)
	float4 texCoord = float4(0, 0, 1, 1);
	texCoord.xy = input.TexCoord * TexcoordOffset.zw + TexcoordOffset.xy;

#			if defined(RENDER_NORMAL)
	texCoord.z = max(1, 0.0013333333 * positionCS.z + 0.8);

	float falloff = 1;
#				if defined(RENDER_NORMAL_FALLOFF)
#					if defined(SKINNED)
	falloff = dot(normalMS, normalize(EyePos.xyz - positionWS.xyz));
#					else
	falloff = dot(normalMS, normalize(EyePos.xyz - positionMS.xyz));
#					endif
#				endif
	texCoord.w = EyePos.w * falloff;
#			endif

	vsout.TexCoord0 = texCoord;
#		endif

#		if defined(RENDER_SHADOWMAP_PB)
	vsout.TexCoord1.x = ParabolaParam.x * length(positionCSPerspective);
	vsout.TexCoord1.y = positionCS.w;
	precise float parabolaParam = ParabolaParam.y * positionCS.z;
	vsout.TexCoord1.z = parabolaParam * 0.5 + 0.5;
#		elif defined(ALPHA_TEST) && (defined(RENDER_DEPTH) || defined(RENDER_SHADOWMAP))
	float4 texCoord1 = float4(0, 0, 0, 0);
	texCoord1.xy = positionCS.zw;
	texCoord1.zw = input.TexCoord * TexcoordOffset.zw + TexcoordOffset.xy;

	vsout.TexCoord1 = texCoord1;
#		elif defined(ADDITIONAL_ALPHA_MASK)
	vsout.TexCoord1 = positionCS.zw;
#		elif defined(DEBUG_SHADOWSPLIT)
	vsout.Depth = positionCS.z;
#		endif

#		if defined(RENDER_SHADOWMASK_ANY)
	vsout.Alpha.x = 1 - pow(saturate(dot(positionCS.xyz, positionCS.xyz) / ShadowFadeParam.x), 8);

#			if defined(SKINNED)
	vsout.PositionMS.xyz = positionWS.xyz;
#			else
	vsout.PositionMS.xyz = positionMS.xyz;
#			endif
	vsout.PositionMS.w = positionCS.z;
#		endif

#		if (defined(ALPHA_TEST) && defined(VC)) || defined(LOCALMAP_FOGOFWAR)
#			if defined(RENDER_SHADOWMASK_ANY)
	vsout.Alpha.y = input.Color.w;
#			elif !defined(TREE_ANIM)
	vsout.Alpha.x = input.Color.w;
#			endif
#		endif

#	endif

#	if defined(OFFSET_DEPTH)
	vsout.PositionCS.z += 10.0;
#	endif

	return vsout;
}
#endif

// The depth pass and the flat-projection shadow map passes are drawn curved; the Soft Body feature binds
// these stages for nothing else
#if defined(SOFT_BODY_CURVE) && defined(SOFT_BODY_UTILITY_CURVE)
#	define SOFT_BODY_CLIP PositionCS
#	define SOFT_BODY_WORLD SoftBodyWorldPosition
#	include "SoftBody/Hull.hlsli"

#	if defined(DOMAINSHADER)
[domain("tri")] RasterOutput main(SoftBody::PatchConstants constants, float3 uvw : SV_DomainLocation, const OutputPatch<VS_OUTPUT, 3> patch) {
	RasterOutput vsout;
	SOFT_BODY_BLEND(PositionCS);
#		if defined(ALPHA_TEST) && (defined(RENDER_DEPTH) || defined(RENDER_SHADOWMAP)) || defined(ADDITIONAL_ALPHA_MASK)
	SOFT_BODY_BLEND(TexCoord1);
#		endif
#		if defined(ALPHA_TEST) && defined(VC) && !defined(TREE_ANIM)
	SOFT_BODY_BLEND(Alpha);
#		endif

	vsout.PositionCS += SoftBody::GetBulge(patch[0].SoftBodyCurve, patch[1].SoftBodyCurve, patch[2].SoftBodyCurve,
		patch[0].SoftBodyWorldPosition, patch[1].SoftBodyWorldPosition, patch[2].SoftBodyWorldPosition, uvw).Clip;
#		if defined(RENDER_SHADOWMAP) && defined(RENDER_SHADOWMAP_CLAMPED)
	vsout.PositionCS.z = max(0, vsout.PositionCS.z);
#		endif
#		if defined(ALPHA_TEST) && (defined(RENDER_DEPTH) || defined(RENDER_SHADOWMAP)) || defined(ADDITIONAL_ALPHA_MASK)
	vsout.TexCoord1.xy = vsout.PositionCS.zw;
#		endif
	return vsout;
}
#	endif
#endif

typedef VS_OUTPUT PS_INPUT;

struct PS_OUTPUT
{
	float4 Color: SV_Target0;
};

#ifdef PSHADER

SamplerState SampBaseSampler : register(s0);
SamplerState SampNormalSampler : register(s1);
SamplerState SampDepthSampler : register(s2);
SamplerState SampShadowMapSampler : register(s3);
SamplerComparisonState SampShadowMapSamplerComp : register(s4);
SamplerState SampStencilSampler : register(s5);
SamplerComparisonState SampFocusShadowMapSamplerComp : register(s6);
SamplerState SampGrayscaleSampler : register(s7);

Texture2D<float4> TexBaseSampler : register(t0);
Texture2D<float4> TexNormalSampler : register(t1);
Texture2D<float4> TexDepthUtilitySampler : register(t2);
Texture2DArray<float4> TexShadowMapSampler : register(t3);
Texture2DArray<float4> TexShadowMapSamplerComp : register(t4);
Texture2D<uint4> TexStencilSampler : register(t5);
Texture2DArray<float4> TexFocusShadowMapSamplerComp : register(t6);
Texture2D<float4> TexGrayscaleSampler : register(t7);

cbuffer PerTechnique : register(b0)
{
	float4 VPOSOffset : packoffset(c0);
	float4 ShadowSampleParam : packoffset(c1);    // fPoissonRadiusScale / iShadowMapResolution in z and w
	float4 EndSplitDistances : packoffset(c2);    // cascade end distances int xyz, cascade count int z
	float4 StartSplitDistances : packoffset(c3);  // cascade start ditances int xyz, 4 int z
	float4 FocusShadowFadeParam : packoffset(c4);
}

cbuffer PerMaterial : register(b1)
{
	float RefractionPower : packoffset(c0);
	float4 BaseColor : packoffset(c1);
}

cbuffer PerGeometry : register(b2)
{
	float4 DebugColor : packoffset(c0);
	float4 PropertyColor : packoffset(c1);
	float4 AlphaTestRef : packoffset(c2);
	float4 ShadowLightParam : packoffset(c3);  // Falloff in x, ShadowDistance squared in z
	float4x3 FocusShadowMapProj[4] : packoffset(c4);
#	if defined(RENDER_SHADOWMASK)
	float4x3 ShadowMapProj[3] : packoffset(c16);  // 16, 19, 22
#	elif defined(RENDER_SHADOWMASKSPOT) || defined(RENDER_SHADOWMASKPB) || defined(RENDER_SHADOWMASKDPB)
	float4x4 ShadowMapProj[3] : packoffset(c16);
#	endif
}

cbuffer AlphaTestRefCB : register(b11)
{
	float AlphaTestRefRS : packoffset(c0);
}

float SampleShadowPCF(Texture2DArray<float4> tex, SamplerComparisonState samp, float2 baseUV, float layerIndex, float compareValue, float2x2 rotationMatrix, float radius)
{
	float visibility = 0.0;
	[unroll] for (int i = 0; i < 8; i++)
	{
		float2 offset = mul(Random::SpiralSampleOffsets8[i], rotationMatrix) * radius;
		visibility += tex.SampleCmpLevelZero(samp, float3(baseUV + offset, layerIndex), compareValue).x;
	}
	return visibility / 8.0;
}

float SampleShadow3x3(Texture2DArray<float4> tex, SamplerComparisonState samp, float2 baseUV, float layerIndex, float compareValue, float2 texelSize)
{
	float visibility = 0.0;
	[unroll] for (int y = -1; y <= 1; y++)
	{
		[unroll] for (int x = -1; x <= 1; x++)
		{
			const float2 uv = baseUV + float2(x, y) * texelSize;
			visibility += tex.SampleCmpLevelZero(samp, float3(uv, layerIndex), compareValue).x;
		}
	}
	return visibility / 9.0;
}

float SampleDualParaboloidShadowPCF(Texture2DArray<float4> tex, SamplerComparisonState samp, float2 baseUV, float layerIndex, float compareValue, float2x2 rotationMatrix, float radius, bool lowerHalf)
{
	float visibility = 0.0;
	[unroll] for (int i = 0; i < 8; i++)
	{
		float2 offset = mul(Random::SpiralSampleOffsets8[i], rotationMatrix) * radius;
		float2 uv = baseUV + offset;
		uv.y = lowerHalf ? max(uv.y, 0.5) : min(uv.y, 0.5);
		visibility += tex.SampleCmpLevelZero(samp, float3(uv, layerIndex), compareValue).x;
	}
	return visibility / 8.0;
}

// ---------------------------------------------------------------------------------------------
// Local edit 2026-10-01 (v1) / 2026-10-17 (v2.5), omni / hemisphere shadow lights only.
// Original file and work log: <mod root>\_SSPLS_edit_20261001.
// SampleDualParaboloidShadowPCF rotates its 8 taps by per-pixel per-frame noise (grain that relies on TAA/DLSS)
// and compares every tap against the centre depth, so on surfaces at an angle to the light the taps hit the
// receiver itself: layered acne bands, worst on paraboloid maps whose texels are large.
// v1 kept the 8 taps without rotation and moved each tap's compare value along the receiver plane, but dropped
// all bias where that plane was steep - which is exactly the light/shadow boundary - so the shadow-map texel
// grid showed there as blocks, also just past the boundary where skin transmission and soft lighting still
// carry light.
// v2 moves the lookup point off the surface along its geometric normal (rebuilt from the depth buffer, averaging
// the four neighbour quadrants that have no depth jump) by SHADOW_NORMAL_OFFSET_TEXELS paraboloid texels x (1 - N.L),
// and clamps the receiver-plane gradient to SHADOW_RPDB_MAX_TEXELS texels of depth change across the kernel instead
// of dropping it. The gradient is taken from the surface itself, not the offset point: the offset is constant per
// triangle, so its screen-space derivatives step at triangle edges and drew lines along the mesh edges (v2.1).
// v2.4 replaces the fixed 8-tap spiral, whose taps showed the texel blocks along shadow edges, with the 5x5
// optimised PCF from The Witness (9 bilinear compares weighted to a smooth tent; MJP's Shadows sample).
// v2.5 widens it to the 7x7 version (16 bilinear compares) for softer shadow edges overall.
// Spot, sun and focus shadows are unchanged.
// ---------------------------------------------------------------------------------------------

static const float SHADOW_NORMAL_OFFSET_TEXELS = 1.0;  // lookup offset at grazing / back-facing receivers (v2.2: 2.0, leaked light into contact shadows)
static const float SHADOW_RPDB_MAX_TEXELS = 4.0;       // max receiver-plane depth change across the kernel radius
static const float SHADOW_NORMAL_MAX_JUMP = 0.02;      // relative camera-distance jump that invalidates the normal

float GetShadowMapTexelSize(Texture2DArray<float4> tex)
{
	uint width, height, elements;
	tex.GetDimensions(width, height, elements);
	return 1.0 / max(width, 1u);
}

// World size of one paraboloid shadow-map texel at this light-space position (vertical axis of the stacked
// hemispheres, the coarser one).
float GetParaboloidTexelWorldSize(float3 positionLS, float texelSize)
{
	float3 direction = positionLS * rsqrt(max(dot(positionLS, positionLS), 1e-20));
	float2 paraboloid = direction.xy / (abs(direction.z) + 1.0);
	return length(positionLS) * 8.0 * texelSize / (1.0 + dot(paraboloid, paraboloid));
}

// xy: compare-value gradient per shadow-map UV, z: slope bias. Must be called in uniform control flow.
float3 GetShadowReceiverPlane(float2 shadowMapUv, float compareValue, float radius, float texelSize, float maxAdjust, out bool clamped)
{
	const float2 duvdx = ddx_fine(shadowMapUv);
	const float2 duvdy = ddy_fine(shadowMapUv);
	const float dzdx = ddx_fine(compareValue);
	const float dzdy = ddy_fine(compareValue);
	const float det = duvdx.x * duvdy.y - duvdx.y * duvdy.x;
	clamped = false;
	if (abs(det) < 1e-14)
		return 0;

	float2 gradient = float2(dzdx * duvdy.y - duvdx.y * dzdy, duvdx.x * dzdy - dzdx * duvdy.x) / det;
	const float adjust = max(abs(gradient.x), abs(gradient.y)) * radius;
	if (adjust > maxAdjust) {
		gradient *= maxAdjust / adjust;
		clamped = true;
	}

	return float3(gradient, (abs(gradient.x) + abs(gradient.y)) * texelSize);
}

// ShadowMapProj and the depth-buffer rebuild only exist for the shadow-mask techniques.
#	if defined(RENDER_SHADOWMASK_ANY)
#	if defined(RENDER_DEPTH)
float3 ReconstructShadowMaskPositionMS(float2 pixel)
{
	float2 depthUv = pixel * VPOSOffset.xy + VPOSOffset.zw;
	float depth = TexDepthUtilitySampler.Sample(SampDepthSampler, depthUv).x;
	depthUv = depthUv * FrameBuffer::DynamicResolutionParams2.xy;
	float4 positionCS = float4(2 * float2(depthUv.x, -depthUv.y + 1) - 1, depth, 1);
	float4 positionMS = mul(FrameBuffer::CameraViewProjInverse, positionCS);
	return positionMS.xyz / positionMS.w;
}
#	endif

float3 GetCameraFacingNormal(float3 normal, float3 positionMS)
{
	normal *= rsqrt(max(dot(normal, normal), 1e-20));
	return dot(normal, positionMS) > 0 ? -normal : normal;  // positions are camera-relative
}

// xyz: geometric normal facing the camera (positions are camera-relative), w: 1 if usable.
// Only the depth-buffer (deferred) shadow mask can rebuild it; the per-object pass gets no offset.
float4 GetShadowReceiverNormal(float3 positionMS, float2 pixel)
{
#	if defined(RENDER_DEPTH)
	const float3 left = ReconstructShadowMaskPositionMS(pixel - float2(1, 0)) - positionMS;
	const float3 right = ReconstructShadowMaskPositionMS(pixel + float2(1, 0)) - positionMS;
	const float3 up = ReconstructShadowMaskPositionMS(pixel - float2(0, 1)) - positionMS;
	const float3 down = ReconstructShadowMaskPositionMS(pixel + float2(0, 1)) - positionMS;
	const float distance = length(positionMS);
	const float maxJump = SHADOW_NORMAL_MAX_JUMP * distance;
	const float okLeft = abs(length(positionMS + left) - distance) < maxJump ? 1.0 : 0.0;
	const float okRight = abs(length(positionMS + right) - distance) < maxJump ? 1.0 : 0.0;
	const float okUp = abs(length(positionMS + up) - distance) < maxJump ? 1.0 : 0.0;
	const float okDown = abs(length(positionMS + down) - distance) < maxJump ? 1.0 : 0.0;
	float3 normal = GetCameraFacingNormal(cross(right, up), positionMS) * (okRight * okUp);
	normal += GetCameraFacingNormal(cross(up, left), positionMS) * (okUp * okLeft);
	normal += GetCameraFacingNormal(cross(left, down), positionMS) * (okLeft * okDown);
	normal += GetCameraFacingNormal(cross(down, right), positionMS) * (okDown * okRight);
	const float normalLength = length(normal);
	const bool valid = normalLength > 1e-6;
	normal = valid ? normal / normalLength : float3(0, 0, 1);
	return float4(normal, valid ? 1.0 : 0.0);
#	else
	return float4(0, 0, 1, 0);
#	endif
}

float3 GetShadowLookupOffsetLS(float3 positionLS, float4 receiverNormalMS, float texelWorldSize)
{
	float3 normalLS = mul(transpose(ShadowMapProj[0]), float4(receiverNormalMS.xyz, 0)).xyz;
	normalLS *= rsqrt(max(dot(normalLS, normalLS), 1e-20));
	const float3 lightDirectionLS = -positionLS * rsqrt(max(dot(positionLS, positionLS), 1e-20));
	const float scale = saturate(1.0 - dot(normalLS, lightDirectionLS)) * receiverNormalMS.w;
	return normalLS * (SHADOW_NORMAL_OFFSET_TEXELS * texelWorldSize * scale);
}
#	endif  // RENDER_SHADOWMASK_ANY

float SampleParaboloidShadowFixed(Texture2DArray<float4> tex, SamplerComparisonState samp, float2 baseUV, float layerIndex, float compareValue, float3 receiverPlane, float radius, bool lowerHalf)
{
	float visibility = 0.0;
	[unroll] for (int i = 0; i < 8; i++)
	{
		float2 offset = Random::SpiralSampleOffsets8[i] * radius;
		float2 uv = baseUV + offset;
		uv.y = lowerHalf ? max(uv.y, 0.5) : min(uv.y, 0.5);
		visibility += tex.SampleCmpLevelZero(samp, float3(uv, layerIndex), compareValue + dot(receiverPlane.xy, offset) - receiverPlane.z).x;
	}
	return visibility / 8.0;
}

// 7x7 optimised PCF (The Witness, as in MJP's Shadows sample): 16 bilinear compares whose weights and offsets add up
// to a smooth tent over 7x7 texels. The receiver-plane correction is applied from the lookup centre to each tap.
float SampleParaboloidShadowSmooth(Texture2DArray<float4> tex, SamplerComparisonState samp, float2 baseUV, float layerIndex, float compareValue, float3 receiverPlane, float texelSize, bool lowerHalf)
{
	const float2 texel = baseUV / texelSize;
	float2 corner = floor(texel + 0.5);
	const float s = texel.x + 0.5 - corner.x;
	const float t = texel.y + 0.5 - corner.y;
	corner = (corner - 0.5) * texelSize;

	const float4 uw = float4(5 * s - 6, 11 * s - 28, -(11 * s + 17), -(5 * s + 1));
	const float4 u = float4((4 * s - 5) / uw.x - 3, (4 * s - 16) / uw.y - 1, -(7 * s + 5) / uw.z + 1, -s / uw.w + 3) * texelSize;
	const float4 vw = float4(5 * t - 6, 11 * t - 28, -(11 * t + 17), -(5 * t + 1));
	const float4 v = float4((4 * t - 5) / vw.x - 3, (4 * t - 16) / vw.y - 1, -(7 * t + 5) / vw.z + 1, -t / vw.w + 3) * texelSize;

	float visibility = 0.0;
	[unroll] for (int j = 0; j < 4; j++)
	{
		[unroll] for (int i = 0; i < 4; i++)
		{
			float2 uv = corner + float2(u[i], v[j]);
			const float compare = compareValue + dot(receiverPlane.xy, uv - baseUV) - receiverPlane.z;
			uv.y = lowerHalf ? max(uv.y, 0.5) : min(uv.y, 0.5);
			visibility += uw[i] * vw[j] * tex.SampleCmpLevelZero(samp, float3(uv, layerIndex), compare).x;
		}
	}
	return visibility / 2704.0;
}

#	if defined(SHADOW_TERMINATOR_DEBUG) && defined(RENDER_SHADOWMASK_ANY)
// Debug build only: stripes where the receiver-plane gradient was clamped, checker where no normal could be built.
float ApplyShadowTerminatorDebug(float visibility, float2 pixel, bool clamped, float4 receiverNormalMS)
{
	const uint2 p = uint2(pixel);
	if (receiverNormalMS.w == 0 && ((p.x / 4 + p.y / 4) & 1))
		return visibility * 0.25;
	if (clamped && ((p.y / 3) & 1))
		return visibility * 0.5;
	return visibility;
}
#	endif

PS_OUTPUT main(PS_INPUT input)
{
	PS_OUTPUT psout;

#	if defined(ADDITIONAL_ALPHA_MASK)
	uint2 alphaMask = input.PositionCS.xy;
	alphaMask.x = ((alphaMask.x << 2) & 12);
	alphaMask.x = (alphaMask.y & 3) | (alphaMask.x & ~3);
	const float maskValues[16] = {
		0.003922,
		0.533333,
		0.133333,
		0.666667,
		0.800000,
		0.266667,
		0.933333,
		0.400000,
		0.200000,
		0.733333,
		0.066667,
		0.600000,
		0.996078,
		0.466667,
		0.866667,
		0.333333,
	};

	if (AlphaTestRef.w - maskValues[alphaMask.x] < 0) {
		discard;
	}
#	endif

	float2 baseTexCoord = 0;
#	if !(defined(RENDER_DEPTH) && defined(RENDER_SHADOWMASK_ANY)) && SHADOWFILTER != 2
#		if (defined(RENDER_DEPTH) || defined(RENDER_SHADOWMAP)) && defined(ALPHA_TEST) && !defined(RENDER_SHADOWMAP_PB)
	baseTexCoord = input.TexCoord1.zw;
#		elif (defined(ALPHA_TEST) && ((!defined(RENDER_DEPTH) && !defined(RENDER_SHADOWMAP)) || defined(RENDER_SHADOWMAP_PB))) || defined(RENDER_NORMAL) || defined(DEBUG_SHADOWSPLIT) || defined(RENDER_BASE_TEXTURE)
	baseTexCoord = input.TexCoord0.xy;
#		endif
#	endif
	float4 baseColor = TexBaseSampler.SampleBias(SampBaseSampler, baseTexCoord, SharedData::MipBias);

#	if defined(RENDER_SHADOWMAP_PB)
	if (input.TexCoord1.z < 0) {
		discard;
	}
#	endif

	float alpha = 1;
#	if defined(ALPHA_TEST) && !(defined(RENDER_SHADOWMASK_ANY) && defined(RENDER_DEPTH))
	alpha = baseColor.w;
#		if defined(DEPTH_WRITE_DECALS) && !defined(GRAYSCALE_MASK)
	alpha = saturate(1.05 * alpha);
#		endif
#		if defined(OPAQUE_EFFECT)
	alpha *= BaseColor.w * PropertyColor.w;
#		endif
#		if (defined(RENDER_DEPTH) || defined(RENDER_SHADOWMAP) || ((defined(RENDER_NORMAL) || defined(RENDER_NORMAL_CLEAR)) && defined(DEBUG_COLOR))) && defined(VC) && !defined(TREE_ANIM) && !defined(LOD_OBJECT)
	alpha *= input.Alpha;
#		elif defined(RENDER_SHADOWMASK_ANY) && defined(VC)
	alpha *= input.Alpha.y;
#		endif
#		if defined(GRAYSCALE_TO_ALPHA)
	float grayScaleColor = TexGrayscaleSampler.SampleBias(SampGrayscaleSampler, float2(baseColor.w, alpha), SharedData::MipBias).w;
	if (grayScaleColor - AlphaTestRef.x < 0) {
		discard;
	}
#		endif
#		if defined(GRAYSCALE_MASK)
	if (baseColor.y - AlphaTestRef.x < 0) {
		discard;
	}
#		elif !defined(RENDER_SHADOWMAP)
	if (alpha - AlphaTestRef.x < 0) {
		discard;
	}
#		endif
#	endif

#	if defined(RENDER_SHADOWMASK_ANY)
	float4 shadowColor = 1;

	uint stencilValue = 0;
	float shadowMapDepth = 0;
#		if defined(RENDER_DEPTH)
	float2 depthUv = input.PositionCS.xy * VPOSOffset.xy + VPOSOffset.zw;
	float depth = TexDepthUtilitySampler.Sample(SampDepthSampler, depthUv).x;

	shadowMapDepth = depth;

#			if defined(FOCUS_SHADOW)
	uint3 stencilDimensions;
	TexStencilSampler.GetDimensions(0, stencilDimensions.x, stencilDimensions.y, stencilDimensions.z);
	stencilValue = TexStencilSampler.Load(float3(stencilDimensions.xy * depthUv, 0)).x;
#			endif
	depthUv = depthUv * FrameBuffer::DynamicResolutionParams2.xy;
	float4 positionCS = float4(2 * float2(depthUv.x, -depthUv.y + 1) - 1, depth, 1);
	float4 positionMS = mul(FrameBuffer::CameraViewProjInverse, positionCS);
	positionMS.xyz = positionMS.xyz / positionMS.w;

	float fadeFactor = 1 - pow(saturate(dot(positionMS.xyz, positionMS.xyz) / ShadowLightParam.z), 8);
#		else
	float4 positionMS = input.PositionMS.xyzw;

	shadowMapDepth = positionMS.w;

	float fadeFactor = input.Alpha.x;
#		endif

	float noise = Random::InterleavedGradientNoise(input.PositionCS.xy, SharedData::FrameCount);

	float2 rotation;
	sincos(Math::TAU * noise, rotation.y, rotation.x);
	float2x2 rotationMatrix = float2x2(rotation.x, rotation.y, -rotation.y, rotation.x);

#		if defined(RENDER_SHADOWMASK)
	if (SharedData::InInterior)
		shadowColor = float4(0, 0, 0, 0);

	if (EndSplitDistances.z >= shadowMapDepth) {
		float4x3 lightProjectionMatrix = ShadowMapProj[0];
		float shadowMapThreshold = AlphaTestRef.y;
		float cascadeIndex = 0;
		if (2.5 < EndSplitDistances.w && EndSplitDistances.y < shadowMapDepth) {
			lightProjectionMatrix = ShadowMapProj[2];
			shadowMapThreshold = AlphaTestRef.z;
			cascadeIndex = 2;
		} else if (EndSplitDistances.x < shadowMapDepth) {
			lightProjectionMatrix = ShadowMapProj[1];
			shadowMapThreshold = AlphaTestRef.z;
			cascadeIndex = 1;
		}

		float shadowVisibility = 0;

		float3 positionLS = mul(transpose(lightProjectionMatrix), float4(positionMS.xyz, 1)).xyz;
		float shadowMapCompareValue = positionLS.z - shadowMapThreshold;

#			if SHADOWFILTER == 0
		float shadowMapValue = TexShadowMapSampler.Sample(SampShadowMapSampler, float3(positionLS.xy, cascadeIndex)).x;
		if (shadowMapValue >= shadowMapCompareValue) {
			shadowVisibility = 1;
		}
#			elif SHADOWFILTER == 1
		shadowVisibility = TexShadowMapSamplerComp.SampleCmpLevelZero(SampShadowMapSamplerComp, float3(positionLS.xy, cascadeIndex), shadowMapCompareValue).x;
#			elif SHADOWFILTER == 2
		shadowVisibility = SampleShadow3x3(TexShadowMapSamplerComp, SampShadowMapSamplerComp, positionLS.xy, cascadeIndex, shadowMapCompareValue, ShadowSampleParam.zw);
#			elif SHADOWFILTER == 4 || SHADOWFILTER == 8
		shadowVisibility = SampleShadowPCF(TexShadowMapSamplerComp, SampShadowMapSamplerComp, positionLS.xy, cascadeIndex, shadowMapCompareValue, rotationMatrix, ShadowSampleParam.z);
#			endif

		if (cascadeIndex < 1 && StartSplitDistances.y < shadowMapDepth) {
			float cascade1ShadowVisibility = 0;

			float3 cascade1PositionLS = mul(transpose(ShadowMapProj[1]), float4(positionMS.xyz, 1)).xyz;
			float cascade1ShadowMapCompareValue = cascade1PositionLS.z - AlphaTestRef.z;

#			if SHADOWFILTER == 0
			float cascade1ShadowMapValue = TexShadowMapSampler.Sample(SampShadowMapSampler, float3(cascade1PositionLS.xy, 1)).x;
			if (cascade1ShadowMapValue >= cascade1ShadowMapCompareValue) {
				cascade1ShadowVisibility = 1;
			}
#			elif SHADOWFILTER == 1
			cascade1ShadowVisibility = TexShadowMapSamplerComp.SampleCmpLevelZero(SampShadowMapSamplerComp, float3(cascade1PositionLS.xy, 1), cascade1ShadowMapCompareValue).x;
#			elif SHADOWFILTER == 2
			cascade1ShadowVisibility = SampleShadow3x3(TexShadowMapSamplerComp, SampShadowMapSamplerComp, cascade1PositionLS.xy, 1, cascade1ShadowMapCompareValue, ShadowSampleParam.zw);
#			elif SHADOWFILTER == 4 || SHADOWFILTER == 8
			cascade1ShadowVisibility = SampleShadowPCF(TexShadowMapSamplerComp, SampShadowMapSamplerComp, cascade1PositionLS.xy, 1, cascade1ShadowMapCompareValue, rotationMatrix, ShadowSampleParam.z);
#			endif

			float cascade1BlendFactor = smoothstep(0, 1, (shadowMapDepth - StartSplitDistances.y) / (EndSplitDistances.x - StartSplitDistances.y));
			shadowVisibility = lerp(shadowVisibility, cascade1ShadowVisibility, cascade1BlendFactor);

			shadowMapThreshold = AlphaTestRef.z;
		}

		if (stencilValue != 0) {
			uint focusShadowIndex = stencilValue - 1;
			float3 focusShadowMapPosition = mul(transpose(FocusShadowMapProj[focusShadowIndex]), float4(positionMS.xyz, 1));
			float3 focusShadowMapUv = float3(focusShadowMapPosition.xy, StartSplitDistances.w + focusShadowIndex);
			float focusShadowMapCompareValue = focusShadowMapPosition.z - 3 * shadowMapThreshold;
#			if SHADOWFILTER == 4 || SHADOWFILTER == 8
			float focusShadowVisibility = SampleShadowPCF(TexFocusShadowMapSamplerComp, SampFocusShadowMapSamplerComp, focusShadowMapUv.xy, focusShadowMapUv.z, focusShadowMapCompareValue, rotationMatrix, ShadowSampleParam.z);
#			elif SHADOWFILTER == 2
			float focusShadowVisibility = SampleShadow3x3(TexFocusShadowMapSamplerComp, SampFocusShadowMapSamplerComp, focusShadowMapUv.xy, focusShadowMapUv.z, focusShadowMapCompareValue, ShadowSampleParam.zw);
#			else
			float focusShadowVisibility = TexFocusShadowMapSamplerComp.SampleCmpLevelZero(SampFocusShadowMapSamplerComp, focusShadowMapUv, focusShadowMapCompareValue).x;
#			endif
			float focusShadowFade = FocusShadowFadeParam[focusShadowIndex];
			shadowVisibility = min(shadowVisibility, lerp(1, focusShadowVisibility, focusShadowFade));
		}

		shadowColor.xyzw = lerp(1.0 * !SharedData::InInterior, shadowVisibility, fadeFactor);
	}
#		elif defined(RENDER_SHADOWMASKSPOT)
	float4 positionLS = mul(transpose(ShadowMapProj[0]), float4(positionMS.xyz, 1));
	positionLS.xyz /= positionLS.w;
	float2 shadowMapUv = positionLS.xy * 0.5 + 0.5;
	float shadowBaseVisibility = 0;
#			if SHADOWFILTER == 0
	float shadowMapValue = TexShadowMapSampler.Sample(SampShadowMapSampler, float3(shadowMapUv, EndSplitDistances.x)).x;
	if (shadowMapValue >= positionLS.z - AlphaTestRef.y) {
		shadowBaseVisibility = 1;
	}
#			elif SHADOWFILTER == 1
	shadowBaseVisibility = TexShadowMapSamplerComp.SampleCmpLevelZero(SampShadowMapSamplerComp, float3(shadowMapUv, EndSplitDistances.x), positionLS.z - AlphaTestRef.y).x;
#			elif SHADOWFILTER == 2
	shadowBaseVisibility = SampleShadow3x3(TexShadowMapSamplerComp, SampShadowMapSamplerComp, shadowMapUv, EndSplitDistances.x, positionLS.z - AlphaTestRef.y, ShadowSampleParam.zw);
#			elif SHADOWFILTER == 4 || SHADOWFILTER == 8
	shadowBaseVisibility = SampleShadowPCF(TexShadowMapSamplerComp, SampShadowMapSamplerComp, shadowMapUv, EndSplitDistances.x, positionLS.z - AlphaTestRef.y, rotationMatrix, ShadowSampleParam.z);
#			endif
	float shadowVisibilityFactor = pow(2 * length(0.5 * positionLS.xy), ShadowLightParam.x);
	float shadowVisibility = shadowBaseVisibility - shadowVisibilityFactor * shadowBaseVisibility;

	if (stencilValue != 0) {
		uint focusShadowIndex = stencilValue - 1;
		float3 focusShadowMapPosition = mul(transpose(FocusShadowMapProj[focusShadowIndex]), float4(positionMS.xyz, 1));
		float3 focusShadowMapUv = float3(focusShadowMapPosition.xy, StartSplitDistances.w + focusShadowIndex);
		float focusShadowMapCompareValue = focusShadowMapPosition.z - 3 * AlphaTestRef.y;
		float focusShadowVisibility = 0;
#			if SHADOWFILTER == 0
		float shadowMapValue = TexShadowMapSampler.Sample(SampShadowMapSampler, focusShadowMapUv).x;
		if (shadowMapValue >= focusShadowMapCompareValue) {
			focusShadowVisibility = 1;
		}
#			elif SHADOWFILTER == 1
		focusShadowVisibility = TexShadowMapSamplerComp.SampleCmpLevelZero(SampShadowMapSamplerComp, focusShadowMapUv, focusShadowMapCompareValue).x;
#			elif SHADOWFILTER == 2
		focusShadowVisibility = SampleShadow3x3(TexShadowMapSamplerComp, SampShadowMapSamplerComp, focusShadowMapUv.xy, focusShadowMapUv.z, focusShadowMapCompareValue, ShadowSampleParam.zw);
#			elif SHADOWFILTER == 4 || SHADOWFILTER == 8
		focusShadowVisibility = SampleShadowPCF(TexShadowMapSamplerComp, SampShadowMapSamplerComp, focusShadowMapUv.xy, focusShadowMapUv.z, focusShadowMapCompareValue, rotationMatrix, ShadowSampleParam.z);
#			endif
		shadowVisibility = min(shadowVisibility, lerp(1, focusShadowVisibility, FocusShadowFadeParam[focusShadowIndex]));
	}

	shadowColor.xyzw = fadeFactor * shadowVisibility;
#		elif defined(RENDER_SHADOWMASKPB)
	float4 unadjustedPositionLS = mul(transpose(ShadowMapProj[0]), float4(positionMS.xyz, 1));

	float shadowVisibility = 0;

#			if SHADOWFILTER == 4 || SHADOWFILTER == 8
	// Local edit (v1 2026-10-01, v2 2026-10-17): lookup point and receiver plane computed before the branch so the
	// screen-space derivatives stay defined
	float pbTexelSize = GetShadowMapTexelSize(TexShadowMapSamplerComp);
	float3 pbSurfacePositionLS = unadjustedPositionLS.xyz / unadjustedPositionLS.w;
	float pbTexelWorldSize = GetParaboloidTexelWorldSize(pbSurfacePositionLS, pbTexelSize);
	float3 pbSurfaceLightDirection = normalize(normalize(pbSurfacePositionLS) + float3(0, 0, 1));
	float2 pbSurfaceUv = pbSurfaceLightDirection.xy / pbSurfaceLightDirection.z * 0.5 + 0.5;
	float pbSurfaceCompareValue = saturate(length(pbSurfacePositionLS) / ShadowLightParam.x) - AlphaTestRef.y;
	bool pbClamped;
	float3 pbReceiverPlane = GetShadowReceiverPlane(pbSurfaceUv, pbSurfaceCompareValue, 3.5 * pbTexelSize, pbTexelSize, SHADOW_RPDB_MAX_TEXELS * pbTexelWorldSize / ShadowLightParam.x, pbClamped);
	float4 pbReceiverNormal = GetShadowReceiverNormal(positionMS.xyz, input.PositionCS.xy);
	float3 pbPositionLS = pbSurfacePositionLS + GetShadowLookupOffsetLS(pbSurfacePositionLS, pbReceiverNormal, pbTexelWorldSize);
	float3 pbLightDirection = normalize(normalize(pbPositionLS) + float3(0, 0, 1));
	float2 pbShadowMapUv = pbLightDirection.xy / pbLightDirection.z * 0.5 + 0.5;
	float pbShadowMapCompareValue = saturate(length(pbPositionLS) / ShadowLightParam.x) - AlphaTestRef.y;
#			endif

	if (unadjustedPositionLS.z * 0.5 + 0.5 >= 0) {
		float3 positionLS = unadjustedPositionLS.xyz / unadjustedPositionLS.w;
		float3 lightDirection = normalize(normalize(positionLS) + float3(0, 0, 1));
		float2 shadowMapUv = lightDirection.xy / lightDirection.z * 0.5 + 0.5;
		float shadowMapCompareValue = saturate(length(positionLS) / ShadowLightParam.x) - AlphaTestRef.y;
#			if SHADOWFILTER == 0
		float shadowMapValue = TexShadowMapSampler.Sample(SampShadowMapSampler, float3(shadowMapUv, EndSplitDistances.x)).x;
		if (shadowMapValue >= shadowMapCompareValue) {
			shadowVisibility = 1;
		}
#			elif SHADOWFILTER == 1
		shadowVisibility = TexShadowMapSamplerComp.SampleCmpLevelZero(SampShadowMapSamplerComp, float3(shadowMapUv, EndSplitDistances.x), shadowMapCompareValue).x;
#			elif SHADOWFILTER == 2
		shadowVisibility = SampleShadow3x3(TexShadowMapSamplerComp, SampShadowMapSamplerComp, shadowMapUv, EndSplitDistances.x, shadowMapCompareValue, ShadowSampleParam.zw);
#			elif SHADOWFILTER == 4 || SHADOWFILTER == 8
		shadowVisibility = SampleParaboloidShadowSmooth(TexShadowMapSamplerComp, SampShadowMapSamplerComp, pbShadowMapUv, EndSplitDistances.x, pbShadowMapCompareValue, pbReceiverPlane, pbTexelSize, false);
#				if defined(SHADOW_TERMINATOR_DEBUG)
		shadowVisibility = ApplyShadowTerminatorDebug(shadowVisibility, input.PositionCS.xy, pbClamped, pbReceiverNormal);
#				endif
#			endif
	} else {
		shadowVisibility = 1;
	}

	shadowColor.xyzw = fadeFactor * shadowVisibility;
#		elif defined(RENDER_SHADOWMASKDPB)
	float3 positionLS = mul(transpose(ShadowMapProj[0]), float4(positionMS.xyz, 1)).xyz;

	bool lowerHalf = positionLS.z * 0.5 + 0.5 < 0;
	float3 normalizedPositionLS = normalize(positionLS);

	float shadowMapCompareValue = saturate(length(positionLS) / ShadowLightParam.x) - AlphaTestRef.y;

	float3 positionOffset = lowerHalf ? float3(0, 0, -1) : float3(0, 0, 1);
	float3 lightDirection = normalize(normalizedPositionLS + positionOffset);
	float2 shadowMapUv = lightDirection.xy / lightDirection.z * 0.5 + 0.5;
	shadowMapUv.y = lowerHalf ? 1.0 - 0.5 * shadowMapUv.y : 0.5 * shadowMapUv.y;

	float shadowVisibility = 0;
#			if SHADOWFILTER == 0
	float shadowMapValue = TexShadowMapSampler.Sample(SampShadowMapSampler, float3(shadowMapUv, EndSplitDistances.x)).x;
	if (shadowMapValue >= shadowMapCompareValue) {
		shadowVisibility = 1;
	}
#			elif SHADOWFILTER == 1
	shadowVisibility = TexShadowMapSamplerComp.SampleCmpLevelZero(SampShadowMapSamplerComp, float3(shadowMapUv, EndSplitDistances.x), shadowMapCompareValue).x;
#			elif SHADOWFILTER == 2
	shadowVisibility = SampleShadow3x3(TexShadowMapSamplerComp, SampShadowMapSamplerComp, shadowMapUv, EndSplitDistances.x, shadowMapCompareValue, ShadowSampleParam.zw);
#			elif SHADOWFILTER == 4 || SHADOWFILTER == 8
	// Local edit (v2.2 2026-10-17): offset lookup point, clamped receiver plane taken from the surface itself
	float dpbTexelSize = GetShadowMapTexelSize(TexShadowMapSamplerComp);
	float dpbTexelWorldSize = GetParaboloidTexelWorldSize(positionLS, dpbTexelSize);
	float4 dpbReceiverNormal = GetShadowReceiverNormal(positionMS.xyz, input.PositionCS.xy);
	float3 dpbPositionLS = positionLS + GetShadowLookupOffsetLS(positionLS, dpbReceiverNormal, dpbTexelWorldSize);
	bool dpbLowerHalf = dpbPositionLS.z * 0.5 + 0.5 < 0;
	float dpbCompareValue = saturate(length(dpbPositionLS) / ShadowLightParam.x) - AlphaTestRef.y;
	float3 dpbLightDirection = normalize(normalize(dpbPositionLS) + (dpbLowerHalf ? float3(0, 0, -1) : float3(0, 0, 1)));
	float2 dpbShadowMapUv = dpbLightDirection.xy / dpbLightDirection.z * 0.5 + 0.5;
	dpbShadowMapUv.y = dpbLowerHalf ? 1.0 - 0.5 * dpbShadowMapUv.y : 0.5 * dpbShadowMapUv.y;
	bool dpbClamped;
	float3 receiverPlane = GetShadowReceiverPlane(shadowMapUv, shadowMapCompareValue, 3.5 * dpbTexelSize, dpbTexelSize, SHADOW_RPDB_MAX_TEXELS * dpbTexelWorldSize / ShadowLightParam.x, dpbClamped);
	shadowVisibility = SampleParaboloidShadowSmooth(TexShadowMapSamplerComp, SampShadowMapSamplerComp, dpbShadowMapUv, EndSplitDistances.x, dpbCompareValue, receiverPlane, dpbTexelSize, dpbLowerHalf);
#				if defined(SHADOW_TERMINATOR_DEBUG)
	shadowVisibility = ApplyShadowTerminatorDebug(shadowVisibility, input.PositionCS.xy, dpbClamped, dpbReceiverNormal);
#				endif
#			endif

	shadowColor.xyzw = fadeFactor * shadowVisibility;
#		endif
#	endif

#	if defined(TEXTURE)
	float testAlpha = 1;
#		if defined(RENDER_SHADOWMASK_ANY)
	testAlpha = shadowColor.w;
#		elif defined(DEBUG_SHADOWSPLIT) || defined(RENDER_BASE_TEXTURE)
	testAlpha = baseColor.w;
#		elif defined(LOCALMAP_FOGOFWAR)
	testAlpha = input.Alpha;
#		elif (defined(RENDER_DEPTH) || defined(RENDER_SHADOWMAP)) && defined(ALPHA_TEST)
	testAlpha = alpha;
#		elif defined(STENCIL_ABOVE_WATER)
	testAlpha = 0.5;
#		elif defined(RENDER_NORMAL_CLEAR) && !defined(DEBUG_COLOR)
	testAlpha = 0;
#		endif
	if (-AlphaTestRefRS + testAlpha < 0) {
		discard;
	}
#	endif

#	if defined(RENDER_SHADOWMASK_ANY)
	psout.Color.xyzw = shadowColor;
#	elif defined(DEBUG_SHADOWSPLIT)

	float3 splitFactor = 0;

	if (input.Depth < EndSplitDistances.x) {
		splitFactor.y += 1;
	}
	if (input.Depth < EndSplitDistances.w && input.Depth > EndSplitDistances.z) {
		splitFactor.y += 1;
		splitFactor.z += 1;
	}
	if (input.Depth < EndSplitDistances.y && input.Depth > EndSplitDistances.x) {
		splitFactor.z += 1;
	}
	if (input.Depth < EndSplitDistances.z && input.Depth > EndSplitDistances.y) {
		splitFactor.x += 1;
		splitFactor.y += 1;
	}

#		if defined(DEBUG_COLOR)
	psout.Color.xyz = (-splitFactor.xyz + DebugColor.xyz) * 0.9 + splitFactor.xyz;
#		else
	psout.Color.xyz = (-splitFactor.xyz + baseColor.xyz) * 0.9 + splitFactor.xyz;
#		endif

	psout.Color.w = baseColor.w;
#	elif defined(DEBUG_COLOR)
	psout.Color = float4(DebugColor.xyz, 1);
#	elif defined(RENDER_BASE_TEXTURE)
	psout.Color.xyzw = baseColor;
#	elif defined(LOCALMAP_FOGOFWAR)
	psout.Color = float4(0, 0, 0, input.Alpha);
#	elif defined(GRAYSCALE_MASK)
	psout.Color = float4(input.TexCoord1.x / input.TexCoord1.y, baseColor.yz, alpha);
#	elif (defined(RENDER_SHADOWMAP) && defined(ALPHA_TEST)) || defined(RENDER_SHADOWMAP_PB)
	psout.Color = float4(input.TexCoord1.xxx / input.TexCoord1.yyy, alpha);
#	elif defined(RENDER_DEPTH) && (defined(ALPHA_TEST) || defined(ADDITIONAL_ALPHA_MASK))
	psout.Color = float4(input.TexCoord1.x / input.TexCoord1.y, 1, 1, alpha);
#	elif defined(STENCIL_ABOVE_WATER)
	psout.Color = float4(1, 0, 0, 0.5);
#	elif defined(RENDER_NORMAL_CLEAR)
	psout.Color = float4(0.5, 0.5, 0, 0);
#	elif defined(RENDER_NORMAL)
	float2 normal = 2 * (-0.5 + TexNormalSampler.Sample(SampNormalSampler, input.TexCoord0.xy).xy);
#		if defined(RENDER_NORMAL_CLAMP)
	normal = clamp(normal, -0.1, 0.1);
#		endif
	psout.Color.xy = ((normal * 0.9 + input.Normal.xy) / input.TexCoord0.z) * 0.5 + 0.5;
	psout.Color.z = input.Normal.w * (RefractionPower * input.TexCoord0.w);
	psout.Color.w = 1;
#	else
	psout.Color = float4(1, 1, 1, 1);
#	endif

	return psout;
}

#endif
