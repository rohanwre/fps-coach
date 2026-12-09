shader_type spatial;

// Training-arena surface: a world-space grid (minor lines every `cell` metres,
// brighter major lines every `major_every` cells) so floors and walls line up
// across separate meshes and distance and movement are easy to read.
// Anti-aliased with fwidth, so lines stay clean at any distance.

uniform vec3 base_color : source_color = vec3(0.16, 0.17, 0.19);
uniform vec3 line_color : source_color = vec3(0.22, 0.235, 0.26);
uniform vec3 major_line_color : source_color = vec3(0.3, 0.32, 0.36);
uniform float cell = 1.0;
uniform float major_every = 4.0;
uniform float line_width = 0.018;
uniform float roughness_value = 0.85;
// Darkens surfaces near the floor a little, a cheap stand-in for ambient occlusion.
uniform float floor_shade = 0.18;

varying vec3 world_pos;
varying vec3 world_normal;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

float grid_lines(vec2 p, float size, float width) {
	vec2 cell_pos = abs(fract(p / size - 0.5) - 0.5) * size;
	vec2 aa = fwidth(p) * 1.2;
	vec2 lines = 1.0 - smoothstep(vec2(width) - aa, vec2(width) + aa, cell_pos);
	return max(lines.x, lines.y);
}

void fragment() {
	vec3 n = abs(world_normal);
	vec2 uv = n.y > 0.5 ? world_pos.xz : (n.x > 0.5 ? world_pos.zy : world_pos.xy);
	float minor = grid_lines(uv, cell, line_width);
	float major = grid_lines(uv, cell * major_every, line_width * 1.7);
	vec3 color = mix(base_color, line_color, minor);
	color = mix(color, major_line_color, major);
	if (n.y < 0.5) {
		color *= 1.0 - floor_shade * (1.0 - smoothstep(0.0, 1.2, world_pos.y));
	}
	ALBEDO = color;
	ROUGHNESS = roughness_value;
	SPECULAR = 0.3;
}
