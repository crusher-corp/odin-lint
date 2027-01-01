package values_shape

import "core:encoding/json"
import "core:fmt"

// --- the type of a value in JSON, taken for granted ---

hp_assumed :: proc(text: string) -> (hp: f64, err: json.Error) {
	value := json.parse_string(text) or_return
	defer json.destroy_value(value)
	return value.(json.Object)["hp"].(json.Float), nil // want
}

names_assumed :: proc(list: json.Array) {
	for item in list {
		fmt.println(item.(json.String)) // want
	}
}

hp_half_looked :: proc(value: json.Value) -> f64 {
	object, ok := value.(json.Object)
	if !ok {return 0}
	return object["hp"].(json.Float) // want
}

// --- right ---

hp_looked :: proc(value: json.Value) -> (hp: f64, ok: bool) {
	object := value.(json.Object) or_return
	hp = object["hp"].(json.Float) or_else 10
	return hp, true
}

name_looked :: proc(object: json.Object) -> string {
	if name, ok := object["name"].(json.String); ok {
		return name
	}
	return ""
}

asked_before :: proc(value: json.Value) -> int {
	if _, is_object := value.(json.Object); !is_object {return 0}
	return len(value.(json.Object))
}

asked_by_switch :: proc(value: json.Value) -> int {
	#partial switch _ in value {
	case json.Array:
		return len(value.(json.Array))
	}
	return 0
}

Own :: union {
	int,
	string,
}

own_union :: proc(value: Own) -> int {
	return value.(int)
}

main :: proc() {
	fmt.println(hp_assumed(`{"hp": 1.5}`))
	value, err := json.parse_string(`["a"]`)
	if err != nil {return}
	defer json.destroy_value(value)
	names_assumed(value.(json.Array) or_else nil)
	fmt.println(hp_looked(value), name_looked(nil), asked_before(value), asked_by_switch(value), own_union(1))
	fmt.println(hp_half_looked(value))
}
