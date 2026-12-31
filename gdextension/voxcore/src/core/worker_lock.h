// Engine-agnostic. NO Godot headers here.
//
// A lock the main thread and the workers share. The workers run below normal priority: on a PC whose CPU is full, one that was
// put aside while it held such a lock kept the main thread waiting until its turn came, up to a second. So a thread below normal
// is at normal priority from before it takes the lock until it has let go of it.
#pragma once

#include <mutex>

namespace vox {

class NormalPriority {
public:
	NormalPriority();
	~NormalPriority();
	NormalPriority(const NormalPriority &) = delete;
	NormalPriority &operator=(const NormalPriority &) = delete;

private:
	int was_ = 0;  // 0: nothing to put back
};

class WorkerLock {
	NormalPriority priority_;  // before the lock, so given back after it
	std::lock_guard<std::mutex> lock_;

public:
	explicit WorkerLock(std::mutex &m) :
			lock_(m) {}
};

} // namespace vox
