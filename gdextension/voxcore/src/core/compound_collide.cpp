// Engine-agnostic. NO Godot headers here.
#include "core/compound_collide.h"

#include <Jolt/Jolt.h>

#include <Jolt/Geometry/OrientedBox.h>
#include <Jolt/Physics/Collision/CollideShape.h>
#include <Jolt/Physics/Collision/CollisionDispatch.h>
#include <Jolt/Physics/Collision/Shape/StaticCompoundShape.h>

#include <atomic>
#include <vector>

namespace vox {

namespace {
std::atomic<bool> g_turned{ true };

// As StaticCompoundShape::sCollideShapeVsCompound (shape 2's boxes, each against all of shape 1), but shape 2's are
// chosen by shape 1's turned box.
void collide_compounds(const JPH::Shape *s1, const JPH::Shape *s2, JPH::Vec3Arg scale1, JPH::Vec3Arg scale2, JPH::Mat44Arg at1, JPH::Mat44Arg at2,
		const JPH::SubShapeIDCreator &id1, const JPH::SubShapeIDCreator &id2, const JPH::CollideShapeSettings &settings, JPH::CollideShapeCollector &collector, const JPH::ShapeFilter &filter) {
	const JPH::StaticCompoundShape *c2 = static_cast<const JPH::StaticCompoundShape *>(s2);
	const JPH::Mat44 to2 = at2.InversedRotationTranslation() * at1;
	JPH::AABox box = s1->GetLocalBounds().Scaled(scale1);
	box.ExpandBy(JPH::Vec3::sReplicate(settings.mMaxSeparationDistance));
	// Kept between calls. The calls below are of shape 1 against one box, so never of this function again.
	thread_local std::vector<JPH::uint> found;
	found.resize(c2->GetNumSubShapes());
	const int n = g_turned.load(std::memory_order_relaxed) ? c2->GetIntersectingSubShapes(JPH::OrientedBox(to2, box), found.data(), int(found.size()))
														   : c2->GetIntersectingSubShapes(box.Transformed(to2), found.data(), int(found.size()));
	for (int i = 0; i < n && !collector.ShouldEarlyOut(); ++i) {
		const JPH::CompoundShape::SubShape &sub = c2->GetSubShape(found[size_t(i)]);
		JPH::CollisionDispatch::sCollideShapeVsShape(s1, sub.mShape, scale1, sub.TransformScale(scale2), at1, at2 * sub.GetLocalTransformNoScale(scale2),
				id1, c2->GetSubShapeIDFromIndex(int(found[size_t(i)]), id2), settings, collector, filter);
	}
}
} // namespace

void register_compound_collision() {
	JPH::CollisionDispatch::sRegisterCollideShape(JPH::EShapeSubType::StaticCompound, JPH::EShapeSubType::StaticCompound, collide_compounds);
}

void set_compound_turned(bool on) {
	g_turned = on;
}

} // namespace vox
