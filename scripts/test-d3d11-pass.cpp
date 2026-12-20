#include <libplacebo/d3d11.h>
#include <libplacebo/renderer.h>
#include <cstdio>

// Scaling forces pass creation even on CI runners without a physical GPU.
static bool render(pl_gpu gpu) {
    auto caps = static_cast<pl_fmt_caps>(PL_FMT_CAP_SAMPLEABLE | PL_FMT_CAP_RENDERABLE | PL_FMT_CAP_BLENDABLE);
    auto format = pl_find_fmt(gpu, PL_FMT_UNORM, 4, 8, 8, caps);
    if (!format) return false;

    const unsigned char red[] = {255, 0, 0, 255, 255, 0, 0, 255,
                                 255, 0, 0, 255, 255, 0, 0, 255};
    pl_tex_params input{};
    input.w = input.h = 2;
    input.format = format;
    input.sampleable = true;
    input.initial_data = red;
    pl_tex_params output{};
    output.w = output.h = 1;
    output.format = format;
    output.renderable = true;
    auto src = pl_tex_create(gpu, &input);
    auto dst = pl_tex_create(gpu, &output);
    auto renderer = pl_renderer_create(nullptr, gpu);
    pl_frame image{};
    image.num_planes = 1;
    image.planes[0].texture = src;
    image.planes[0].components = 4;
    for (int i = 0; i < 4; ++i) image.planes[0].component_mapping[i] = i;
    image.repr = pl_color_repr_rgb;
    image.color = pl_color_space_srgb;
    image.crop.x1 = image.crop.y1 = 2;
    auto target = image;
    target.planes[0].texture = dst;
    target.crop.x1 = target.crop.y1 = 1;
    bool ok = src && dst && renderer && pl_render_image(renderer, &image, &target, &pl_render_default_params);
    pl_renderer_destroy(&renderer);
    pl_tex_destroy(gpu, &dst);
    pl_tex_destroy(gpu, &src);
    return ok;
}

int main() {
    pl_d3d11_params params{};
    params.allow_software = params.force_software = true;
    auto device = pl_d3d11_create(nullptr, &params);
    if (!device) {
        std::fputs("D3D11 WARP device creation failed.\n", stderr);
        return 1;
    }
    bool ok = device->software && render(device->gpu);
    pl_d3d11_destroy(&device);
    std::puts(ok ? "D3D11 WARP render passed." : "D3D11 WARP render failed.");
    return ok ? 0 : 1;
}
