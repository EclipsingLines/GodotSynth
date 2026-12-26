extends RefCounted
## Where the map of cue_map_model.gd draws what, in pixels before zooming. The states stand on an
## ellipse, the first one on the left and those it leads to after it, so that every arrow between
## two of them is a straight line and the same cue always gives the same picture. Line numbers have
## no part in it: see picture().
##
## measure() asks the font and is for the main thread; place() works on plain data and can run on
## another. A map with more arrows than FULL_ARROWS gets a simpler placement of its labels.
##
## A layout is {size, nodes, edges, any}.
## nodes: [{rect, area, rows}]: the box, the box with its badge, and its lines of text.
## edges, in the model's order: {points, label, rows}: the arrow, the label's rect, its rows as
## [{text, reason}], reason being the index of the reason a row stands for, -1 for the rows of how
## the switch goes. any: {rect, rows, points}: the badge above the box it leads to.

const NAME_CHARS := 22
const ROW_CHARS := 34
const MAX_REASONS := 3
const BOX_MIN := 96.0
const PAD := 6.0
const START := 20.0
const APART := 8.0   # an arrow and the one back lie this far to each side of the middle
# Room around the map, also for the countdown that hangs below a box.
const MARGIN := Vector2(40.0, 24.0)
# The work of looking for label places grows with the square of the arrows.
const FULL_ARROWS := 48
const ASPECT := 1.8   # the dock is wide


static func make(model: Dictionary, font: Font, font_size: int, scale: float) -> Dictionary:
	return place(model, measure(model, font, font_size, scale), scale)


## What of a model changes the picture: all but the line numbers.
static func picture(model: Dictionary) -> Dictionary:
	var out := model.duplicate(true)
	for list: String in ["nodes", "edges", "any"]:
		for item: Dictionary in out.get(list, []):
			item.erase("line")
			item.erase("game")   # the line of its "transition"
			for reason: Dictionary in item.get("reasons", []):
				reason.erase("line")
	return out


## The rows of every box, badge and label, and the room each takes.
static func measure(model: Dictionary, font: Font, font_size: int, scale: float) -> Dictionary:
	var out := {"line_height": font.get_height(font_size), "nodes": [], "edges": [], "any": []}
	for node: Dictionary in model["nodes"]:
		var rows := _node_rows(node)
		out["nodes"].append({"rows": rows, "size": _text_size(rows, font, font_size, scale)})
	for list: String in ["edges", "any"]:
		for edge: Dictionary in model[list]:
			var rows := _edge_rows(edge, "" if list == "edges" else "any: ")
			out[list].append({"rows": rows, "size": _text_size(_texts(rows), font, font_size, scale)})
	return out


static func place(model: Dictionary, sizes: Dictionary, scale: float) -> Dictionary:
	# Further apart until every label has a clear place of its own, within reason.
	var full := (model["edges"] as Array).size() <= FULL_ARROWS
	var out: Dictionary = {}
	for spread: float in [1.0, 1.2, 1.45, 1.7]:
		out = _place(model, sizes, scale, spread, full)
		if not full or out.get("unclear", 0) == 0:
			break
	out.erase("unclear")
	return out


static func _place(model: Dictionary, sizes: Dictionary, scale: float, spread: float, full: bool) -> Dictionary:
	var nodes: Array = model["nodes"]
	var out := {"size": Vector2.ZERO, "nodes": [], "edges": [], "any": [], "line_height": sizes["line_height"]}
	if nodes.is_empty():
		return out

	var badges: Dictionary = {}   # node -> index into model["any"]
	for i: int in (model["any"] as Array).size():
		badges[model["any"][i]["to"]] = i

	# Each state with its badge, around (0, 0) at the middle of its box.
	var parts: Array[Dictionary] = []
	for i: int in nodes.size():
		var rows: PackedStringArray = sizes["nodes"][i]["rows"]
		var box: Vector2 = sizes["nodes"][i]["size"]
		box.x = maxf(box.x, BOX_MIN * scale)
		var rect := Rect2(-box / 2.0, box)
		var part := {"rect": rect, "area": rect, "rows": rows, "badge": Rect2(), "badge_rows": []}
		if badges.has(i):
			var size: Vector2 = sizes["any"][badges[i]]["size"]
			part["badge_rows"] = sizes["any"][badges[i]]["rows"]
			part["badge"] = Rect2(Vector2(-size.x / 2.0, rect.position.y - 14.0 * scale - size.y), size)
			part["area"] = (part["area"] as Rect2).merge(part["badge"])
		# Room for the dot and arrow that mark where play() starts.
		if nodes[i]["initial"]:
			part["area"] = (part["area"] as Rect2).merge(Rect2(rect.position - Vector2(START, 4.0) * scale, Vector2(START, 8.0) * scale))
		parts.append(part)

	var gap := Vector2(60.0 * scale, 34.0 * scale)
	for label: Dictionary in sizes["edges"]:
		gap.x = maxf(gap.x, minf(label["size"].x + 40.0 * scale, 150.0 * scale))
	# Two states side by side need room between them for both labels, one above the other.
	var order := _order(nodes.size(), model["edges"])
	var places := _places(parts, order, gap * spread)

	var bounds := Rect2()
	var centres: Array[Vector2] = []
	centres.resize(nodes.size())
	for slot: int in order.size():
		centres[order[slot]] = places[slot]
	for i: int in nodes.size():
		var part := parts[i]
		for key: String in ["rect", "area", "badge"]:
			if (part[key] as Rect2).has_area():
				part[key] = Rect2((part[key] as Rect2).position + centres[i], (part[key] as Rect2).size)
		bounds = part["area"] if i == 0 else bounds.merge(part["area"])

	var taken: Array[Rect2] = []
	for part: Dictionary in parts:
		taken.append(part["area"])
	var pairs: Dictionary = {}
	for edge: Dictionary in model["edges"]:
		pairs[Vector2i(edge["from"], edge["to"])] = true
	var middle := Vector2.ZERO
	for centre: Vector2 in centres:
		middle += centre / centres.size()

	# All arrows first: a label should keep off the other arrows too.
	var arrows: Array[PackedVector2Array] = []
	for edge: Dictionary in model["edges"]:
		var aside := APART * scale if pairs.has(Vector2i(edge["to"], edge["from"])) else 0.0
		arrows.append(_arrow(parts, edge["from"], edge["to"], aside, middle, scale, full))
	var around: Array[Rect2] = []   # of each arrow, to pass over those that are far
	for arrow: PackedVector2Array in arrows:
		var rect := Rect2(arrow[0], Vector2.ZERO)
		for point: Vector2 in arrow:
			rect = rect.expand(point)
		around.append(rect)
	for i: int in arrows.size():
		var placed := _place_label(arrows, around, i, sizes["edges"][i]["size"], taken, scale, full)
		var label: Rect2 = placed[0]
		if not placed[1]:
			out["unclear"] = int(out.get("unclear", 0)) + 1
		taken.append(label)
		bounds = bounds.merge(label)
		for point: Vector2 in arrows[i]:
			bounds = bounds.expand(point)
		out["edges"].append({"points": arrows[i], "label": label, "rows": sizes["edges"][i]["rows"]})

	for i: int in (model["any"] as Array).size():
		var part := parts[model["any"][i]["to"]]
		var badge: Rect2 = part["badge"]
		var rect: Rect2 = part["rect"]
		out["any"].append({"rect": badge, "rows": part["badge_rows"],
				"points": PackedVector2Array([Vector2(rect.get_center().x, badge.end.y), Vector2(rect.get_center().x, rect.position.y)])})

	# Everything from (margin, margin) on.
	var shift := MARGIN * scale - bounds.position
	for part: Dictionary in parts:
		out["nodes"].append({"rect": _moved(part["rect"], shift), "area": _moved(part["area"], shift), "rows": part["rows"]})
	for list: String in ["edges", "any"]:
		for item: Dictionary in out[list]:
			item["points"] = Transform2D(0.0, shift) * (item["points"] as PackedVector2Array)
			var key := "label" if list == "edges" else "rect"
			item[key] = _moved(item[key], shift)
	out["size"] = bounds.size + 2.0 * MARGIN * scale
	return out


static func _moved(rect: Rect2, by: Vector2) -> Rect2:
	return Rect2(rect.position + by, rect.size)


static func _node_rows(node: Dictionary) -> PackedStringArray:
	var rows := PackedStringArray([_short(node["name"], NAME_CHARS)])
	var own := PackedStringArray()
	if node["tempo"] > 0.0:
		own.append("%s BPM" % String.num(node["tempo"], 1).trim_suffix(".0"))
	if node["key"] != "":
		own.append(node["key"])
	if not own.is_empty():
		rows.append(_short(" · ".join(own), ROW_CHARS))
	var parts := PackedStringArray()
	for name: String in ["intro", "outro", "hold"]:
		if node[name] > 0:
			parts.append("%s %s" % [name, String.num(node[name], 2).trim_suffix(".0")])
	if not parts.is_empty():
		rows.append(" · ".join(parts))
	if not (node["layers"] as PackedStringArray).is_empty():
		rows.append(_short("+ " + ", ".join(node["layers"]), ROW_CHARS))
	return rows


static func _edge_rows(edge: Dictionary, head: String) -> Array:
	var rows: Array = []
	var reasons: Array = edge["reasons"]
	for i: int in mini(reasons.size(), MAX_REASONS):
		rows.append({"text": _short(head + reasons[i]["short"], ROW_CHARS), "reason": i})
	if reasons.size() > MAX_REASONS:
		rows.append({"text": "+%d more" % (reasons.size() - MAX_REASONS), "reason": MAX_REASONS})
	# Two words about the switch to a row, so that a label stays narrow.
	var how: PackedStringArray = edge["how"]["short"].split(" · ")
	for i: int in range(0, how.size(), 2):
		rows.append({"text": _short(" · ".join(how.slice(i, i + 2)), ROW_CHARS), "reason": -1})
	return rows


static func _texts(rows: Array) -> PackedStringArray:
	return PackedStringArray(rows.map(func(row: Dictionary) -> String: return row["text"]))


static func _short(text: String, chars: int) -> String:
	return text if text.length() <= chars else text.left(chars - 1) + "…"


static func _text_size(rows: PackedStringArray, font: Font, font_size: int, scale: float) -> Vector2:
	var width := 0.0
	for row: String in rows:
		width = maxf(width, font.get_string_size(row, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x)
	return Vector2(ceilf(width) + 2.0 * PAD * scale, rows.size() * font.get_height(font_size) + PAD * scale)


# The first state, then what it leads to, breadth first; what nothing leads to comes last.
static func _order(count: int, edges: Array) -> PackedInt32Array:
	var order := PackedInt32Array()
	for start: int in count:
		if start in order:
			continue
		order.append(start)
		var at := order.size() - 1
		while at < order.size():
			for edge: Dictionary in edges:
				if edge["from"] == order[at] and not edge["to"] in order:
					order.append(edge["to"])
			at += 1
	return order


# Box middles on an ellipse, as small as it can be without two states coming closer than `gap`.
static func _places(parts: Array[Dictionary], order: PackedInt32Array, gap: Vector2) -> PackedVector2Array:
	var count := order.size()
	var places := PackedVector2Array()
	places.resize(count)
	if count == 1:
		return places
	var radius := 30.0
	while true:
		for slot: int in count:
			var angle := PI + TAU * slot / count
			places[slot] = Vector2(cos(angle) * radius * ASPECT, sin(angle) * radius).round()
		if not _crowded(parts, order, places, gap):
			break
		radius *= 1.08
	return places


static func _crowded(parts: Array[Dictionary], order: PackedInt32Array, places: PackedVector2Array, gap: Vector2) -> bool:
	for a: int in order.size():
		var first: Rect2 = _moved(parts[order[a]]["area"], places[a]).grow_individual(gap.x / 2.0, gap.y / 2.0, gap.x / 2.0, gap.y / 2.0)
		for b: int in range(a + 1, order.size()):
			var second: Rect2 = _moved(parts[order[b]]["area"], places[b]).grow_individual(gap.x / 2.0, gap.y / 2.0, gap.x / 2.0, gap.y / 2.0)
			if first.intersects(second):
				return true
	return false


# From box to box, `aside` to the right of the straight way: two points, or a curve where a third
# state is in the way (not looked for without `bent`).
static func _arrow(parts: Array[Dictionary], from: int, to: int, aside: float, middle: Vector2, scale: float, bent: bool) -> PackedVector2Array:
	var a: Vector2 = (parts[from]["rect"] as Rect2).get_center()
	var b: Vector2 = (parts[to]["rect"] as Rect2).get_center()
	var normal := (b - a).normalized().orthogonal() * -1.0
	a += normal * aside
	b += normal * aside
	var points := PackedVector2Array([a, b])
	if bent:
		for bend: float in [0.0, 50.0, -50.0, 110.0, -110.0]:
			var side := normal if normal.dot(middle - (a + b) / 2.0) >= 0.0 else -normal
			var tried := PackedVector2Array([a, b]) if bend == 0.0 else _curve(a, (a + b) / 2.0 + side * bend * scale * 2.0, b)
			var clear := true
			for i: int in parts.size():
				if i != from and i != to and _crosses(tried, (parts[i]["area"] as Rect2).grow(3.0 * scale)):
					clear = false
					break
			if clear:
				points = tried
				break
	return _clipped(_clipped(points, (parts[from]["rect"] as Rect2).grow(2.0 * scale)), (parts[to]["rect"] as Rect2).grow(2.0 * scale), true)


static func _curve(a: Vector2, control: Vector2, b: Vector2) -> PackedVector2Array:
	var points := PackedVector2Array()
	for i: int in 13:
		var t := i / 12.0
		points.append(a.lerp(control, t).lerp(control.lerp(b, t), t))
	return points


static func _crosses(points: PackedVector2Array, rect: Rect2) -> bool:
	for i: int in points.size() - 1:
		if rect.has_point(points[i]) or Geometry2D.segment_intersects_segment(points[i], points[i + 1], rect.position, rect.end) != null \
				or Geometry2D.segment_intersects_segment(points[i], points[i + 1], Vector2(rect.position.x, rect.end.y),
				Vector2(rect.end.x, rect.position.y)) != null:
			return true
	return false


# Without the part inside `rect` at the start, or at the end with `at_end`.
static func _clipped(points: PackedVector2Array, rect: Rect2, at_end: bool = false) -> PackedVector2Array:
	var out := points.duplicate()
	if at_end:
		out.reverse()
	while out.size() > 2 and rect.has_point(out[1]):
		out.remove_at(0)
	if rect.has_point(out[0]) and not rect.has_point(out[1]):
		var inside := out[0]
		var outside := out[1]
		for i: int in 12:
			var half := (inside + outside) / 2.0
			if rect.has_point(half):
				inside = half
			else:
				outside = half
		out[0] = outside
	if at_end:
		out.reverse()
	return out


# Near the middle of the arrow, on its right side first (the arrow back has the other one), where
# it covers least and reads as this arrow's. Returns [rect, whether that place is clear]. Without
# `full` only the boxes and labels are kept off, in fewer places.
static func _place_label(arrows: Array[PackedVector2Array], around: Array[Rect2], own: int, size: Vector2,
		taken: Array[Rect2], scale: float, full: bool) -> Array:
	var points := arrows[own]
	var best := Rect2()
	var best_cost := INF
	var clear := false
	# Beside the arrow, then on the other side or on it, then further off.
	for side: float in ([1.0, -1.0, 0.0, 2.2, -2.2] if full else [1.0, -1.0, 2.2]):
		for t: float in ([0.5, 0.38, 0.62, 0.28, 0.72, 0.18, 0.82] if full else [0.5, 0.35, 0.65]):
			var i := clampi(int(t * (points.size() - 1)), 0, points.size() - 2)
			var at := points[i].lerp(points[i + 1], t * (points.size() - 1) - i)
			var normal := (points[i + 1] - points[i]).normalized().orthogonal() * -1.0
			# How far the box reaches towards the line.
			var reach := absf(normal.x) * size.x / 2.0 + absf(normal.y) * size.y / 2.0 + 3.0 * scale
			var rect := Rect2(at + normal * reach * side - size / 2.0, size)
			var penalty := (0.0 if side == 1.0 else 40.0 + 600.0 * maxf(absf(side) - 1.0, 0.0)) * scale * scale
			var bad := 0.0
			for other: Rect2 in taken:
				if rect.intersects(other):
					bad += rect.intersection(other).get_area() * 4.0
			if full and bad + penalty < best_cost:
				var centre := rect.get_center()
				var mine := _distance(centre, points)
				for k: int in arrows.size():
					if k == own:
						continue
					if around[k].intersects(rect, true) and _crosses(arrows[k], rect):
						bad += 400.0 * scale * scale
					# Closer to another arrow than to its own, it would be taken for that one's.
					# The arrow back runs alongside: there the side tells them apart.
					var near := mine - 12.0 * scale
					if near > 0.0 and around[k].grow(near).has_point(centre) and _distance(centre, arrows[k]) < near:
						bad += 2000.0 * scale * scale
					if bad + penalty >= best_cost:
						break
			var cost := bad + penalty
			if cost < best_cost:
				best = rect
				best_cost = cost
				clear = bad == 0.0 and absf(side) <= 1.0
			if cost == 0.0:
				return [rect, true]
	return [best, clear]


static func _distance(point: Vector2, points: PackedVector2Array) -> float:
	var best := INF
	for i: int in points.size() - 1:
		best = minf(best, Geometry2D.get_closest_point_to_segment(point, points[i], points[i + 1]).distance_to(point))
	return best
