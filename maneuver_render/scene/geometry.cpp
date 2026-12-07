#include "scene_internal.hpp"

namespace navigation {

void Builder::compile_native(const maneuver_state_t *m) {
    maneuver_build_route(m, &path);
    rpath_densify(&path);
    framing_ok = 1;
    if (m->icon != ICON_NONE) {
        float e = maneuver_builtin_elevation(m);
        rpath_set_elevation(e, e);
        rpath_set_ramp_restart(-1);
        rpath_extrude(&path, &mesh, style::ArrowWidth, style::RouteBase, style::RouteTop, 0, 1);
        rpath_set_elevation(0, 0);
        for (int i = 0; i < mesh.vert_count; ++i) {
            const float *v = mesh.verts + i * 6;
            if (v[2] >= -.38f)
                key_point(v[0], v[1], v[2]);
        }
        if (!projected_bounds(projection, 0, 0, frame_bounds))
            failed = true;
        /* Built-in scenes retain their original pose and route. Their
         * route must fit the stock crop, without the retained road layout's inset. */
        const Frame &frame = style::SmallFrame;
        framing_ok = !failed && frame_bounds[0] >= frame.left && frame_bounds[1] >= frame.top &&
                     frame_bounds[2] <= frame.right && frame_bounds[3] <= frame.bottom;
        update_mesh_hash();
    }
}

void Builder::build_maneuver_path(route_path_t *p, const maneuver_state_t *m, float x, float scale, float y) {
    int i;
    maneuver_build_route(m, p);
    float entry_x = p->seg_count ? p->segs[0].x0 : 0;
    x -= entry_x * scale;
    for (i = 0; i < p->seg_count; ++i) {
        route_seg_t *s = &p->segs[i];
        s->x0 = s->x0 * scale + x;
        s->x1 = s->x1 * scale + x;
        s->y0 = s->y0 * scale + y;
        s->y1 = s->y1 * scale + y;
        s->cx = s->cx * scale + x;
        s->cy = s->cy * scale + y;
        s->radius *= scale;
    }
    p->arrow_x = p->arrow_x * scale + x;
    p->arrow_y = p->arrow_y * scale + y;
    rpath_densify(p);
}

static bool collapsed_corner(const route_seg_t &s, float offset, float *x, float *y) {
    float sign = s.end_rad >= s.start_rad ? 1.f : -1.f;
    if (s.type != RSEG_ARC || s.radius + sign * offset > 0) return false;
    float tx0 = -sinf(s.start_rad) * sign, ty0 = cosf(s.start_rad) * sign;
    float tx1 = -sinf(s.end_rad) * sign, ty1 = cosf(s.end_rad) * sign;
    float ex = s.cx + s.radius * cosf(s.end_rad), ey = s.cy + s.radius * sinf(s.end_rad);
    float a = s.cx + s.radius * cosf(s.start_rad) + ty0 * offset;
    float b = s.cy + s.radius * sinf(s.start_rad) - tx0 * offset;
    float c = ex + ty1 * offset, d = ey - tx1 * offset;
    float det = tx0 * ty1 - ty0 * tx1;
    *x = s.cx; *y = s.cy;
    if (fabsf(det) > 1e-5f) {
        float t = ((c - a) * ty1 - (d - b) * tx1) / det;
        *x = a + t * tx0;
        *y = b + t * ty0;
    }
    return true;
}

struct CollapsedCorner {
    float cx, cy, radius;
    float mx, my;
    float tx1, ty1;
    float ex, ey;
};

static int collect_collapsed_corners(const route_path_t &path, float offset, CollapsedCorner *out) {
    int count = 0;
    for (int k = 0; k < path.seg_count && count < RPATH_MAX_SEGS; ++k) {
        const route_seg_t &s = path.segs[k];
        float mx, my;
        if (collapsed_corner(s, offset, &mx, &my)) {
            float sign = s.end_rad >= s.start_rad ? 1.f : -1.f;
            CollapsedCorner &cc = out[count++];
            cc.cx = s.cx;
            cc.cy = s.cy;
            cc.radius = s.radius;
            cc.mx = mx;
            cc.my = my;
            cc.tx1 = -sinf(s.end_rad) * sign;
            cc.ty1 = cosf(s.end_rad) * sign;
            cc.ex = s.cx + s.radius * cosf(s.end_rad);
            cc.ey = s.cy + s.radius * sinf(s.end_rad);
        }
    }
    return count;
}

static void eval_exit_point(const route_path_t &path, int i, float offset, const CollapsedCorner *corners,
                            int corner_count, float *x, float *y) {
    int n = path.pt_count;
    float dx, dy, len;
    if (i >= n) {
        dx = cosf(path.arrow_angle);
        dy = sinf(path.arrow_angle);
        float reach = EXIT_SOLID_REACH + (i - n) * EXIT_FADE_LENGTH;
        *x = path.arrow_x + dx * reach;
        *y = path.arrow_y + dy * reach;
    } else {
        int before = i ? i - 1 : 0, after = i + 1 < n ? i + 1 : n - 1;
        dx = path.px[after] - path.px[before];
        dy = path.py[after] - path.py[before];
        len = sqrtf(dx * dx + dy * dy);
        if (len < 1e-6f) {
            dx = 0;
            dy = 1;
        } else {
            dx /= len;
            dy /= len;
        }
        *x = path.px[i];
        *y = path.py[i];
    }
    float center_x = *x, center_y = *y;
    *x += dy * offset;
    *y -= dx * offset;
    /* A wide road's inner offset can exceed the arrow fillet radius. Collapse
     * that arc to the offset tangents' intersection. Also trim the outgoing
     * line against this corner: a short exit can end before the corner, and
     * connecting it backwards paints a white spur across the approach. */
    for (int k = 0; k < corner_count; ++k) {
        const CollapsedCorner &cc = corners[k];
        int on_arc = fabsf(hypotf(center_x - cc.cx, center_y - cc.cy) - cc.radius) < 1e-5f;
        int on_exit = fabsf((center_x - cc.ex) * cc.ty1 - (center_y - cc.ey) * cc.tx1) < 1e-5f &&
                      (center_x - cc.ex) * cc.tx1 + (center_y - cc.ey) * cc.ty1 >= -1e-5f;
        if (on_arc || (on_exit && (*x - cc.mx) * cc.tx1 + (*y - cc.my) * cc.ty1 < 0)) {
            *x = cc.mx;
            *y = cc.my;
            return;
        }
    }
}

void Builder::exit_point(int i, float offset, float *x, float *y) {
    CollapsedCorner corners[RPATH_MAX_SEGS];
    int corner_count = collect_collapsed_corners(path, offset, corners);
    eval_exit_point(path, i, offset, corners, corner_count, x, y);
}

void Builder::exit_fade_begin(void) {
    float dx = cosf(path.arrow_angle), dy = sinf(path.arrow_angle);
    direction_fade(path.arrow_x + dx * EXIT_ROAD_REACH, path.arrow_y + dy * EXIT_ROAD_REACH, -dx, -dy,
                   exit_fade_length);
}

void Builder::exit_fade_end(void) {
    entry_fade(style::EntryEnd, style::EntryFade);
}

void Builder::exit_strip(float lo, float hi, Color color) {
    if (path.pt_count < 0) {
        exit_fade_end();
        return;
    }
    CollapsedCorner lo_corners[RPATH_MAX_SEGS], hi_corners[RPATH_MAX_SEGS];
    int lo_count = collect_collapsed_corners(path, lo, lo_corners);
    int hi_count = collect_collapsed_corners(path, hi, hi_corners);
    float ax, ay, bx, by;
    eval_exit_point(path, 0, lo, lo_corners, lo_count, &ax, &ay);
    eval_exit_point(path, 0, hi, hi_corners, hi_count, &bx, &by);
    for (int i = 1; i <= path.pt_count + 1; ++i) {
        float cx, cy, dx, dy;
        eval_exit_point(path, i, hi, hi_corners, hi_count, &cx, &cy);
        eval_exit_point(path, i, lo, lo_corners, lo_count, &dx, &dy);
        if (i == path.pt_count + 1) exit_fade_begin();
        triangle(ax, ay, bx, by, cx, cy, color, 1);
        triangle(ax, ay, cx, cy, dx, dy, color, 1);
        ax = dx;
        ay = dy;
        bx = cx;
        by = cy;
    }
    exit_fade_end();
}

void Builder::compile_road(const maneuver_state_t *maneuver) {
    /* Retain the accepted ordinary road shape, framing and soft end fade. */
    {
        build_maneuver_path(&path, maneuver, 0, style::RouteScale, style::RouteOffsetY);
        path.segs[0].y0 = style::EntryEnd;
        rpath_densify(&path);
        rpath_set_elevation(0, 0);
        rpath_set_ramp_restart(-1);
        rpath_extrude(&path, &mesh, style::ArrowWidth, style::RouteBase, style::RouteTop, 0, 1);
        point_count = 0;
        for (int i = 0; i < mesh.vert_count; ++i) {
            const float *v = mesh.verts + i * 6;
            if (v[2] >= -.38f)
                key_point(v[0], v[1], v[2]);
        }
        frame_scene(0);
        update_mesh_hash();

        begin_outline();
        /* Thin curb strips share the pavement's directional end fade. */
        const float half = style::RoadWidth * .5f;
        exit_strip(-half - style::ShoulderWidth, -half, style::Shoulder);
        exit_strip(half, half + style::ShoulderWidth, style::Shoulder);
        exit_strip(-half, half, style::Asphalt);
        end_mask();
    }
}

} // namespace navigation
