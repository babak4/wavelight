// The ink and the water that carries it, ported from the approved mockup.
//
// Places are 0...1 across the field and 0...1 away from the viewer: y = 0 is the nearest water and y = 1 the
// horizon. The nearest water is in the first row of every texture, so a place is also the texture coordinate
// to sample at, and nothing is ever flipped. (Shown as an ordinary image, a texture looks upside down.)
//
// Velocities are in cells of the water's grid a second.

constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);

template <typename Texture>
static float2 size(Texture texture) {
    return float2(texture.get_width(), texture.get_height());
}

/// The place at the middle of a cell.
static float2 place(uint2 cell, float2 size) {
    return (float2(cell) + 0.5) / size;
}

kernel void clear(texture2d<float, access::write> field [[texture(0)]], uint2 cell [[thread_position_in_grid]]) {
    field.write(float4(0), cell);
}

// MARK: - Ink

struct InkDrop {
    float2 place;
    float radius;
    float amount;
    float3 colour;
    /// Varies the shape.
    float seed;
    /// The first cell covered.
    uint2 origin;
};

/// Adds a ragged drop. Runs only over the cells that it covers.
kernel void addDrop(texture2d<float, access::read_write> ink [[texture(0)]],
                    constant InkDrop &drop [[buffer(0)]],
                    uint2 offset [[thread_position_in_grid]]) {
    uint2 cell = drop.origin + offset;
    float2 away = (place(cell, size(ink)) - drop.place) * float2(aspect, 1);
    float distance = length(away);
    float2 direction = distance > 0 ? away / distance : float2(1, 0);

    float edge = 0.72 + 0.4 * noise(direction * 1.6 + drop.seed);
    float reach = distance / drop.radius / edge;
    float thickness = exp(-reach * reach * 1.6)
        * (0.45 + 1.1 * layeredNoise(away / drop.radius * 1.7 + drop.seed));
    ink.write(ink.read(cell) + float4(drop.colour, 1) * thickness * drop.amount, cell);
}

// MARK: - Water

/// Stirs the water where there is ink, so that it curls.
kernel void stir(texture2d<float> velocity [[texture(0)]],
                 texture2d<float> ink [[texture(1)]],
                 texture2d<float, access::write> result [[texture(2)]],
                 constant float &time [[buffer(0)]],
                 constant float &interval [[buffer(1)]],
                 uint2 cell [[thread_position_in_grid]]) {
    const float strength = 170, e = 0.05;
    float2 here = place(cell, size(result));
    float2 p = here * float2(aspect, 1) * 9 + time * 0.3;
    float2 slope = float2(layeredNoise(p + float2(e, 0)) - layeredNoise(p - float2(e, 0)),
                          layeredNoise(p + float2(0, e)) - layeredNoise(p - float2(0, e))) / (2 * e);
    float2 force = float2(slope.y, -slope.x) * strength * min(ink.sample(smooth, here).a, 1.0);
    result.write(float4(velocity.read(cell).xy + force * interval, 0, 0), cell);
}

/// A cell's four neighbours, or the cell itself beyond the edges.
struct Neighbours {
    uint2 left, right, near, far;

    Neighbours(uint2 cell, uint2 size) {
        left = uint2(cell.x > 0 ? cell.x - 1 : 0, cell.y);
        right = uint2(min(cell.x + 1, size.x - 1), cell.y);
        near = uint2(cell.x, cell.y > 0 ? cell.y - 1 : 0);
        far = uint2(cell.x, min(cell.y + 1, size.y - 1));
    }
};

struct Spread {
    float2 place;
    float strength;
};

/// How much more water leaves each cell than enters it, less what new drops push outwards.
kernel void findDivergence(texture2d<float> velocity [[texture(0)]],
                           texture2d<float, access::write> result [[texture(1)]],
                           constant Spread *spreads [[buffer(0)]],
                           constant uint &spreadCount [[buffer(1)]],
                           uint2 cell [[thread_position_in_grid]]) {
    const float radius = 0.03;
    Neighbours next(cell, uint2(size(velocity)));
    float divergence = 0.5 * (velocity.read(next.right).x - velocity.read(next.left).x
                              + velocity.read(next.far).y - velocity.read(next.near).y);
    float2 here = place(cell, size(velocity));
    for (uint index = 0; index < spreadCount; index++) {
        float2 away = (here - spreads[index].place) * float2(aspect, 1);
        divergence -= spreads[index].strength * exp(-dot(away, away) / (radius * radius));
    }
    result.write(float4(divergence), cell);
}

/// One pass towards the pressure that evens out the flow.
kernel void relaxPressure(texture2d<float> pressure [[texture(0)]],
                          texture2d<float> divergence [[texture(1)]],
                          texture2d<float, access::write> result [[texture(2)]],
                          uint2 cell [[thread_position_in_grid]]) {
    Neighbours next(cell, uint2(size(pressure)));
    result.write(float4((pressure.read(next.right).x + pressure.read(next.left).x
                         + pressure.read(next.far).x + pressure.read(next.near).x
                         - divergence.read(cell).x) * 0.25), cell);
}

kernel void applyPressure(texture2d<float> velocity [[texture(0)]],
                          texture2d<float> pressure [[texture(1)]],
                          texture2d<float, access::write> result [[texture(2)]],
                          uint2 cell [[thread_position_in_grid]]) {
    Neighbours next(cell, uint2(size(pressure)));
    float2 slope = 0.5 * float2(pressure.read(next.right).x - pressure.read(next.left).x,
                                pressure.read(next.far).x - pressure.read(next.near).x);
    result.write(float4(velocity.read(cell).xy - slope, 0, 0), cell);
}

/// Moves ink, or the flow itself, along with the water, and lets it fade. Nothing comes in from outside.
kernel void carry(texture2d<float> field [[texture(0)]],
                  texture2d<float> velocity [[texture(1)]],
                  texture2d<float, access::write> result [[texture(2)]],
                  constant float &interval [[buffer(0)]],
                  constant float &decay [[buffer(1)]],
                  uint2 cell [[thread_position_in_grid]]) {
    float2 here = place(cell, size(result));
    float2 source = here - interval * velocity.sample(smooth, here).xy / size(velocity);
    bool isInside = all(source >= 0) && all(source <= 1);
    result.write(isInside ? field.sample(smooth, source) * exp(-decay * interval) : float4(0), cell);
}
