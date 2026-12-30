/// Linear-light product lighting. The smoked lens is a second, depth-tested
/// pass over real board geometry. No photos, sprites or environment assets.
enum StudioLight {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;
struct Vertex { float3 p; short4 n; uchar4 color, codes; };
struct Uniforms {
    float3x3 model;
    float4 scale;
    float4 key;
    float4 status,record;
    float4 statusPos,recordPos,optics;
};
struct Raster {
    float4 position [[position]];
    float3 normal, local, view;
    // Each triangle belongs to one material and control. Interpolating
    // constants on narrow triangles can produce tiny frame-to-frame shifts.
    float3 color [[flat]];
    float movable [[flat]];
    float4 codes [[flat]];
};
// color.w is the moving-part mask. Use identical travel in the
// silhouette, optical and main passes to keep contact shadows aligned.
float3 pressedPosition(Vertex v, constant Uniforms &u) {
    float3 p = v.p;
    if (v.color.w != 0 && v.codes.z == u.key.x)
        p.x -= sign(p.x) * u.scale.z;
    return p;
}
vertex float4 depthOnly(uint i [[vertex_id]], device const Vertex *vertices [[buffer(0)]],
                        constant Uniforms &u [[buffer(1)]]) {
    float3 p = u.model * pressedPosition(vertices[i], u);
    return float4(p.xy*u.scale.xy,0.5f-p.z*0.009f,1.0f);
}
vertex Raster shape(uint i [[vertex_id]], device const Vertex *vertices [[buffer(0)]],
                    constant Uniforms &u [[buffer(1)]]) {
    Vertex v = vertices[i];
    float3 p = u.model * pressedPosition(v, u);
    Raster o;
    o.position = float4(p.xy * u.scale.xy, 0.5f - p.z * 0.009f, 1.0f);
    o.normal = u.model * (float3(v.n.xyz)/32767.0f);
    o.local = v.p;
    o.movable = v.color.w == 0 ? 0.0f : 1.0f;
    o.view = p;
    o.color = float3(v.color.xyz)/255.0f;
    o.codes = float4(v.codes)/float4(1,255,1,1);
    return o;
}
float hash(float3 p) {
    p = fract(p * 0.1031f);
    p += dot(p,p.yzx + 33.33f);
    return fract((p.x+p.y) * p.z);
}
float band(float3 r,float3 l,float width) {
    float u = saturate(dot(r,normalize(l)));
    return exp((u-1.0f) * width);
}
// Extended rectangular light in the reflected hemisphere. Physical
// coordinates keep both sides of the same softbox registered across seams.
float panelLight(float3 p,float3 r,float3 center,float2 halfSize,float feather) {
    float3 axis = normalize(center);
    float3 tangent = normalize(cross(float3(0,1,0),axis));
    float3 up = cross(axis,tangent);
    float facing = dot(r,axis);
    float3 q = p + r * (dot(center-p,axis)/max(0.06f,facing)) - center;
    float2 edge = abs(float2(dot(q,tangent),dot(q,up))) - halfSize;
    float2 glow = 1.0f-smoothstep(-feather,feather,edge);
    return glow.x*glow.y*smoothstep(0.04f,0.24f,facing);
}
// Sample a fixed spiral in millimetres. A flat surface does not shadow
// itself. The short range keeps rim light on the far side of a gap.
float visibility(float3 p, float3 n, float scale, depth2d<float,access::read> buffer) {
    float occlusion = 0;
    float2 ray = float2(0.36f,-0.93f);
    for (int i=0;i<20;i++) {
        float fraction = (float(i)+0.5f)/20.0f;
        float radius = max(1.0f,scale*(0.10f+3.4f*fraction*fraction));
        float2 offset = round(radius*ray);
        ray = float2(-0.737369f*ray.x-0.67549f*ray.y,0.67549f*ray.x-0.737369f*ray.y);
        float2 xy = floor(p.xy) + offset;
        if (any(xy<0) || xy.x>=buffer.get_width() || xy.y>=buffer.get_height()) continue;
        float depth = buffer.read(uint2(xy));
        float3 v = float3(offset.x/scale,-offset.y/scale,(p.z-depth)/0.009f);
        float len2 = dot(v,v);
        float angle = saturate((dot(n,v)-0.015f)*rsqrt(len2+0.0001f)-0.055f);
        float contribution = 1.0f-smoothstep(0.3f,5.8f,len2);
        occlusion += angle*contribution*(offset.y<0 ? 1.33f : 0.86f);
    }
    return exp(-0.206f*occlusion);
}

fragment float4 studio(Raster in [[stage_in]], constant Uniforms &u [[buffer(1)]],
                       texture2d<float> board [[texture(0)]], depth2d<float,access::read> shell [[texture(1)]]) {
    float3 n = normalize(in.normal);
    float3 p = in.local;
    int finish = int(in.codes.x+0.5f);
    float gloss = in.codes.y;
    bool alloy = finish == 2;
    bool lens = finish == 4;
    bool whiteLens = lens && in.color.r > 0.6f;
    bool frosted = lens && in.color.r > 0.22f;
    float3 V = normalize(float3(-in.view.xy*0.013f,1));
    if (finish==10) {
        float diag = smoothstep(-0.55f,0.55f,-p.x + 0.57f*p.y - 6.18f);
        float top = smoothstep(-0.61f,0.61f,p.y - 6.79f);
        float corner = smoothstep(-0.4f,0.4f,-p.x - (p.y-6.79f)*0.74f - 2.3f);
        n = normalize(n + u.model*float3(-0.145f*diag*corner,0.125f*max(top,diag),0)*smoothstep(2.1f,5.64f,p.z));
    }
    if (lens) {
        n = normalize(n + u.model*float3(p.xy*(frosted ? 0.0086f : 0.0061f),0));
    }
    float3 R = reflect(-V,n);
    float fresnel = pow(1.0f - saturate(dot(n,V)),3.1f);
    float3 tint = pow(in.color,float3(2.2f));
    if (finish == 9 && abs(p.z)>3.75f) {
        float phase = (p.x-p.y)*(in.color.r<0.23f ? 0.995f : 1.26f);
        float aa = 1-smoothstep(0.26f,0.85f,fwidth(phase));
        if (in.color.r<0.23f) aa *= smoothstep(7.16f,7.52f,abs(p.z));
        float rib = cos(phase*6.283185f);
        bool graphite = in.color.r < 0.23f;
        tint *= 1+rib*aa*(graphite ? 0.92f : 0.64f);
        if (graphite) tint *= 1.0f+0.19f*aa;
        gloss *= 1+rib*aa*0.61f;
    }
    float3 lamp = float3(0);
    if (in.codes.w == 1) lamp = u.status.xyz;
    if (in.codes.w == 2) lamp = u.record.xyz;
    if (finish == 8) {
        float2 q = float2(p.x+p.z, p.x-p.z)*(in.color.r>0.6f ? 1.10f : 1.92f);
        float2 grid = abs(fract(q)-0.5f);
        float wire = smoothstep(0.26f,0.46f,max(grid.x,grid.y));
        float detail = 1.0f - smoothstep(0.37f,1.01f,max(fwidth(q.x),fwidth(q.y)));
        tint *= mix(0.83f,0.13f + 1.5f*wire,detail);
        gloss *= mix(0.45f,wire,detail);
    }
    // A broad left softbox, an overhead strip and a cool rim on the
    // opposite side. Reflectors move over the bevels as the model turns.
    float key = saturate(dot(n,normalize(float3(-0.58f,0.85f,0.60f))));
    float fill = saturate(dot(n,normalize(float3(0.67f,0.29f,0.55f))));
    float3 diffuse = float3(0.29f,0.30f,0.32f) +
        key*float3(0.71f,0.695f,0.67f) + fill*float3(0.25f,0.27f,0.30f);
    float soft = band(R,float3(-0.47f,0.86f,0.36f),mix(8.0f,33.0f,gloss));
    float edge = band(R,float3(0.95f,0.33f,-0.63f),24.0f);
    float crown = band(R,float3(-0.18f,0.94f,-0.54f),14.0f);
    float sweep = R.x + R.y*0.54f + 0.001f*in.view.y;
    float ribbon = smoothstep(-0.88f,-0.63f,sweep) * (1.0f-smoothstep(-0.58f,-0.1f,sweep)) * saturate(R.z);
    float sparkle = pow(saturate(dot(R,normalize(float3(0.56f,0.81f,0.20f)))),132.0f);
    float3 reflection = (soft*0.51f + crown*0.28f + sparkle*0.48f) * float3(1.0f,0.99f,0.97f)
        + (edge*0.44f+fresnel*0.16f)*float3(0.88f,0.925f,1.0f);
    reflection += (0.055f*ribbon + 0.016f*band(R,float3(0.12f,0.66f,1),6.0f));
    float feather = lens ? (frosted ? 27.0f : 9.0f) : mix(54.0f,18.0f,gloss);
    float softbox = panelLight(in.view,R,float3(-138,-7,9),float2(16,89),feather);
    float contour = panelLight(in.view,R,float3(130,24,-55),float2(15,96),feather);
    float ceilingStrip = panelLight(in.view,R,float3(-30,135,-36),float2(108,14),feather);
    float3 studioRims = float3(1.0f,0.959f,0.905f) * (softbox*0.20f + ceilingStrip*0.46f)
                      + float3(0.84f,0.905f,1.0f) * contour*0.365f;
    float3 lit = tint*diffuse;
    if (alloy) {
        lit *= 1.01f + 0.55f*smoothstep(-0.4f,0.55f,R.y);
        reflection *= 0.5f+1.8f*tint;
    }
    if (finish == 3) reflection *= 0.28f;
    if (finish==10) {
        float fold = max(smoothstep(-0.64f,0.64f,-p.x+0.57f*p.y-6.18f),smoothstep(6.25f,7.39f,p.y));
        lit += smoothstep(2.1f,5.64f,p.z)*(fold*float3(0.036f,0.035f,0.035f)
              + 0.053f * band(R,float3(-0.45f,0.53f,1),5.0f));
    }
    if (finish==9 && in.color.r<0.23f) lit *= 1.27f;
    if (finish == 5) lit += tint*0.12f;
    // Broad studio fill, with black flags at the edges of the softboxes.
    float facing = saturate(n.z);
    float horizon = smoothstep(-0.92f,0.91f,R.y+in.view.y*0.024f);
    float stripLight = exp(-pow(abs(R.x+0.36f+0.08f*R.y)*2.37f,2.0f));
    if (finish==0 || finish==1 || finish==10 || finish==9) {
        float grad = saturate(0.54f + in.view.y*0.026f - in.view.x*0.012f);
        lit *= (0.52f + 0.63f*grad)*mix(0.43f,1.0f,smoothstep(0.11f,0.96f,facing));
        lit += (0.006f + 0.076f*stripLight + 0.070f*soft)*horizon*facing;
        float upper = smoothstep(-13.0f,15.0f,in.view.y - in.view.x*0.25f);
        lit *= 0.75f + upper*0.36f;
        reflection = 0.63f*reflection + studioRims*(0.48f+0.68f*fresnel);
    } else if (finish == 11) {
        // Milky moulding around the Mini 2 electronics. Diffuse wrap and
        // a soft depth band suggest the backing under the translucent wall.
        float core = 1.0f-smoothstep(1.1f,4.68f,abs(p.z+0.32f));
        float edgeLight = smoothstep(0.45f,0.95f,1.0f-facing);
        float3 wrap = mix(float3(0.42f,0.43f,0.44f),lit,0.61f);
        lit = wrap*(1.0f-0.165f*core) + 0.075f*edgeLight + 0.04f*stripLight;
        reflection *= 0.58f;
    } else if (alloy) {
        lit *= 0.58f + 0.55f*horizon + 0.23f*stripLight;
        reflection += 0.075f*stripLight*facing + studioRims * (0.43f + tint);
    }
    lit += reflection * gloss;
    float grain = hash(floor(p*14.0f)) - 0.5f;
    lit *= 1.0f + grain*(alloy ? 0.13f : 0.113f);
    float opacity = 1.0f;
    if (lens) {
        float sweepX = R.x * 0.81f - R.y*0.23f + in.view.x*0.007f;
        float sheen = exp(-pow(abs(sweepX+0.63f)*4.25f,2.0f)) * smoothstep(-0.4f,0.4f,R.z);
        float strip = smoothstep(0.018f,0.14f,sweepX+0.99f) * (1.0f-smoothstep(0.145f,0.5f,sweepX+0.99f));
        float glaze = smoothstep(-0.48f,0.61f,R.y);
        float roll = 1.0f-smoothstep(0.63f,1.0f,abs(R.z));
        opacity = (whiteLens ? 0.705f : (frosted ? 0.659f : 0.32f)) + fresnel*(whiteLens ? 0.27f : (frosted ? 0.103f : 0.60f));
        lit = tint * diffuse * (whiteLens ? 0.98f : (frosted ? 0.77f : 0.54f));
        lit += 0.78f*reflection + (0.018f*roll + 0.044f*glaze + 0.114f*sheen + 0.050f*strip) * (frosted ? 0.265f : 1.0f);
        // A dielectric slab follows Snell's law. At oblique angles the
        // longer optical path scatters more light. Work in linear color.
        float eta = u.optics.x;
        float3 T = refract(-V,n,1.0f/eta);
        float cosine = saturate(dot(n,V));
        float path = u.optics.y/max(0.44f,-dot(T,n));
        float f0 = pow((eta-1.0f)/(eta+1.0f),2.0f);
        float F = f0 + (1.0f-f0)*pow(1.0f-cosine,5.0f);
        float2 scale = float2(1.0f,-1.0f)*u.key.y;
        float2 xy = in.position.xy + (T.xy+V.xy)*scale*path;
        float blur = u.optics.z * u.key.y * (1.0f+0.54f*(1.0f-cosine));
        float2 imageSize = float2(board.get_width(),board.get_height());
        constexpr sampler filter2d(coord::normalized,address::clamp_to_edge,filter::linear);
        float4 bottom = board.sample(filter2d,xy/imageSize)*4.0f;
        for(int i=0; i<8; ++i) {
            float a = i*2.39996f;
            float2 tap = float2(cos(a),sin(a))*blur*sqrt((i+0.5f)*0.25f);
            bottom += board.sample(filter2d,(xy+tap)/imageSize);
        }
        bottom /= 12;
        if (frosted && !whiteLens && u.optics.w > 0.51f) {
            lit = lit*0.645f;
            opacity = 0.658f;
        }
        if (whiteLens) {
            float neutral = dot(lit,float3(0.299f,0.587f,0.114f));
            lit = mix(lit,float3(neutral),0.71f);
            lit *= u.key.w;
        }
        float extinction = -log(max(0.01f,1.0f-opacity))/u.optics.y;
        float transmission = exp(-extinction*path)*(1.0f-F);
        // Sidewalls are darker because light crosses the tinted edge.
        float front = saturate(dot(n,u.model[2]));
        transmission *= smoothstep(0.025f,0.61f,front);
        transmission *= (0.18f + 0.82f*smoothstep(0.02f,0.46f,cosine));
        float diffusion = u.optics.w;
        lit *= 1.0f + grain*(0.035f+diffusion*0.219f);
        lit = mix(lit,bottom.rgb/max(bottom.a,0.01f),transmission*bottom.a);
        // A broad strip at camera left and a softer reflection opposite.
        // Narrow clear highlights and wider diffused highlights move with
        // the local surface normal, never with a screen-space decal.
        float spread = mix(3.85f,2.25f,diffusion);
        float stripX = (R.x + 0.12f + R.y * 0.17f)*spread;
        float left = exp(-stripX*stripX);
        float right = exp(-pow(abs(R.x-0.66f)*3.8f,2.0f));
        float panel = (left + right*0.42f) * smoothstep(-0.3f,0.9f,R.z);
        float amount = whiteLens ? 0.053f : (frosted ? 0.061f : 0.115f);
        // The bevel looks through much more resin than the middle.
        // Retain the continuous rim even at grazing angles.
        float rim = smoothstep(0.38f,0.99f,front);
        if (!whiteLens) {
            lit *= mix(0.49f,1.0f,rim);
            panel *= 0.25f + 0.75f*rim;
        }
        lit += amount*panel*float3(0.995f,0.99f,0.98f) + reflection*F*(1.0f-diffusion);
        // Absorption in the smoked cover is stronger away from the
        // overhead light. Preserve warmer components below the glass.
        float overhead = smoothstep(-18.0f,22.0f,in.view.y-0.32f*in.view.x);
        if (!whiteLens) lit *= mix(0.54f,1.03f,overhead);
        lit += studioRims*(frosted ? 0.21f : 0.32f)*(0.48f+0.52f*rim);
        if (!frosted) {
            // A tall side reflector catches the polished return of the
            // window. Its highlight slides off the edge as the body turns.
            float profile = abs(dot(V,u.model[2]));
            float side = 1.0f-smoothstep(0.06f,0.69f,profile);
            float highlight = exp(-pow(abs(R.z+0.39f)*3.7f,2.0f));
            lit += side*(0.065f + 0.41f*highlight)*smoothstep(0.24f,0.68f,front);
        }
        opacity = 1.0f;
    }
    // Fine mould parting lines follow the case, including the rolled ends.
    if (finish == 10 || (finish == 9 && in.color.r<0.23f)) {
        float z = p.z+(finish == 10 ? 5.16f : 5.25f);
        float feather = max(0.03f,fwidth(z)*0.62f);
        float groove = 1-smoothstep(0.02f,0.08f+feather,abs(z));
        float lip = 1-smoothstep(0.02f,0.08f+feather,abs(z-0.115f));
        lit = lit*(1-0.68f*groove) + 0.022f*lip;
    }
    if (u.key.z == 0.0f) {
        lit *= visibility(in.position.xyz,n,u.key.y,shell);
    }
    // Compress the shoulder of the exposure curve on silver clips.
    // Preserve color ratios and keep the printed badge distinct in glare.
    float peak = max(lit.r,max(lit.g,lit.b));
    if (peak > 0.50f && finish != 6) {
        float ceiling = alloy && in.color.r < 0.9f ? 0.78f : 0.99f;
        float range = ceiling-0.50f;
        lit *= (0.50f+range*(1.0f-exp((0.50f-peak)/range)))/peak;
    }
    // The fixed rim shades the recessed cap. Key interaction never emits light.
    if (in.movable > 0.5f && abs(in.codes.z-u.key.x)<0.2f) {
        float bevel = 1.0f-abs(dot(n,u.model[0]));
        float shadow = (finish == 5 ? 0.09f : 0.24f) + 0.51f*saturate(bevel);
        lit *= 1.0f-shadow*u.scale.w;
    }
    float3 a=p-u.statusPos.xyz, b=p-u.recordPos.xyz;
    lit += (u.status.xyz * exp(-dot(a,a)*0.26f) + u.record.xyz * exp(-dot(b,b)*0.26f))*0.15f;
    if (finish == 6) lit = mix(lit,lit * 0.28f + lamp * 1.46f,saturate(dot(lamp,float3(5))));
    return float4(lit,opacity);
}
"""#
}
