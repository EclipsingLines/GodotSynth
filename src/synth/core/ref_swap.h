#ifndef SYNTH_REF_SWAP_H
#define SYNTH_REF_SWAP_H

#include <godot_cpp/classes/ref.hpp>
#include <cstring>

namespace godot {

// Audio thread. Moves a reference without counting it: copying or dropping a Ref
// calls into the engine, which locks a mutex of the object. A Ref is a pointer.
template <typename T>
void synth_swap_refs(Ref<T> &r_a, Ref<T> &r_b) {
	static_assert(sizeof(Ref<T>) == sizeof(T *), "Ref is more than a pointer");
	unsigned char held[sizeof(Ref<T>)];
	std::memcpy(held, static_cast<void *>(&r_a), sizeof(held));
	std::memcpy(static_cast<void *>(&r_a), static_cast<void *>(&r_b), sizeof(held));
	std::memcpy(static_cast<void *>(&r_b), held, sizeof(held));
}

} // namespace godot

#endif // SYNTH_REF_SWAP_H
