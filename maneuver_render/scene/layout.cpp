#include "scene_internal.hpp"

namespace navigation {

void Builder::key_point(float x, float h, float y) {
    /* Extruded triangle lists repeat quad corners within a few vertices; skip
     * recent exact duplicates so projected_bounds() stays bit-identical with fewer taps. */
    int start = point_count > 6 ? point_count - 6 : 0;
    for (int j = start; j < point_count; ++j) {
        if (points[j][0] == x && points[j][1] == h && points[j][2] == y)
            return;
    }
    if (point_count >= MaxKeys) {
        failed = true;
        return;
    }
    points[point_count][0] = x;
    points[point_count][1] = h;
    points[point_count++][2] = y;
}

bool Builder::projected_bounds(const float m[16], float px, float py, float b[4]) {
    int i;
    b[0] = b[1] = 1e6f;
    b[2] = b[3] = -1e6f;
    if (point_count <= 0)
        return false;
    for (i = 0; i < point_count; ++i) {
        float x = points[i][0] - px, h = points[i][1], y = points[i][2] - py;
        float w = m[3] * x + m[7] * h + m[11] * y + m[15];
        if (!std::isfinite(w) || w <= 1e-6f)
            return false;
        float sx = (1 + (m[0] * x + m[4] * h + m[8] * y + m[12]) / w) * (style::SourceWidth * .5f);
        float sy = (1 - (m[1] * x + m[5] * h + m[9] * y + m[13]) / w) * (style::SourceHeight * .5f);
        if (!std::isfinite(sx) || !std::isfinite(sy))
            return false;
        if (sx < b[0])
            b[0] = sx;
        if (sy < b[1])
            b[1] = sy;
        if (sx > b[2])
            b[2] = sx;
        if (sy > b[3])
            b[3] = sy;
    }
    return true;
}

void Builder::frame_scene(float arrow_x) {
    static const int k_iy_order[9] = {0, -1, 1, -2, 2, -3, 3, -4, 4};
    const Frame &frame = style::SmallContent;
    float m[16], best = 1e9f;
    bool any_valid = false;
    int best_ix = 0, best_iy = 0;
    int center = static_cast<int>(std::floor(arrow_x * 100.f + 0.5f));
    if (center < -50)
        center = -50;
    if (center > 50)
        center = 50;
    camera_pan(0, 0);
    camera_sync();
    camera_matrix(m);
    for (int yi = 0; yi < 9; ++yi) {
        int iy = k_iy_order[yi];
        float py = iy * .02f;
        float py_cost = fabsf(py) * 12.f;
        if (any_valid && py_cost > best)
            continue;
        for (int dir = 0; dir < 2; ++dir) {
            int step = dir == 0 ? 1 : -1;
            int ix_start = dir == 0 ? center : center - 1;
            for (int ix = ix_start; ix >= -50 && ix <= 50; ix += step) {
                float px = ix * .01f, b[4], cost, overflow = 0;
                float dx = fabsf(px - arrow_x);
                float pan_overflow = dx > .04f ? (dx - .04f) * 100.f : 0.f;
                float base_cost = pan_overflow * 10000.f + dx * 100.f + py_cost;
                if (any_valid && base_cost > best) {
                    if ((dir == 0 && px >= arrow_x) || (dir == 1 && px <= arrow_x))
                        break;
                    continue;
                }
                if (!projected_bounds(m, px, py, b))
                    continue;
                if (b[0] < frame.left)
                    overflow += frame.left - b[0];
                if (b[1] < frame.top)
                    overflow += frame.top - b[1];
                if (b[2] > frame.right)
                    overflow += b[2] - frame.right;
                if (b[3] > frame.bottom)
                    overflow += b[3] - frame.bottom;
                /* At most a small (~6px) compromise on route centering. */
                overflow += pan_overflow;
                cost = overflow * 10000.f + dx * 100.f + py_cost;
                if (!any_valid || cost < best ||
                    (cost == best && (iy < best_iy || (iy == best_iy && ix < best_ix)))) {
                    any_valid = true;
                    best = cost;
                    best_ix = ix;
                    best_iy = iy;
                    camera_x = px;
                    camera_y = py;
                    framing_ok = overflow < .01f;
                    memcpy(frame_bounds, b, sizeof(frame_bounds));
                }
            }
        }
    }
    if (!any_valid) {
        failed = true;
        framing_ok = 0;
    }
    camera_pan(camera_x, camera_y);
    camera_sync();
}

} // namespace navigation
