#include <gdextension_interface.h>

#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/open_xrapi_extension.hpp>
#include <godot_cpp/classes/open_xr_extension_wrapper_extension.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <atomic>
#include <cstdint>

using namespace godot;

constexpr int32_t XR_SUCCESS = 0;
constexpr int32_t XR_TYPE_PASSTHROUGH_CREATE_INFO_HTC = 1000317001;
constexpr int32_t XR_TYPE_PASSTHROUGH_COLOR_HTC = 1000317002;
constexpr int32_t XR_TYPE_COMPOSITION_LAYER_PASSTHROUGH_HTC = 1000317004;
constexpr int32_t XR_PASSTHROUGH_FORM_PLANAR_HTC = 0;
constexpr uint64_t XR_COMPOSITION_LAYER_BLEND_TEXTURE_SOURCE_ALPHA_BIT = 0x00000002;

struct XrPassthroughCreateInfoHTC {
	int32_t type;
	const void *next;
	int32_t form;
};

struct XrPassthroughColorHTC {
	int32_t type;
	const void *next;
	float alpha;
};

struct XrCompositionLayerPassthroughHTC {
	int32_t type;
	const void *next;
	uint64_t layer_flags;
	uint64_t space;
	uint64_t passthrough;
	XrPassthroughColorHTC color;
};

using PFN_xrCreatePassthroughHTC = int32_t (*)(
		uint64_t session,
		const XrPassthroughCreateInfoHTC *create_info,
		uint64_t *passthrough);
using PFN_xrDestroyPassthroughHTC = int32_t (*)(uint64_t passthrough);

namespace godot {

class HTCPassthroughExtension : public OpenXRExtensionWrapperExtension {
	GDCLASS(HTCPassthroughExtension, OpenXRExtensionWrapperExtension)

public:
	Dictionary _get_requested_extensions(uint64_t) override {
		Dictionary extensions;
		extensions["XR_HTC_passthrough"] = reinterpret_cast<uint64_t>(&extension_enabled_);
		return extensions;
	}

	void _on_session_created(uint64_t session) override {
		if (!extension_enabled_) {
			UtilityFunctions::printerr("XR_HTC_passthrough was not enabled by the runtime.");
			return;
		}
		const Ref<OpenXRAPIExtension> api = get_openxr_api();
		if (api.is_null()) {
			UtilityFunctions::printerr("OpenXR API extension is unavailable.");
			return;
		}

		const auto create_passthrough = reinterpret_cast<PFN_xrCreatePassthroughHTC>(
				api->get_instance_proc_addr("xrCreatePassthroughHTC"));
		const auto destroy_passthrough = reinterpret_cast<PFN_xrDestroyPassthroughHTC>(
				api->get_instance_proc_addr("xrDestroyPassthroughHTC"));
		if (create_passthrough == nullptr || destroy_passthrough == nullptr) {
			UtilityFunctions::printerr("VIVE passthrough extension functions are unavailable.");
			return;
		}

		const XrPassthroughCreateInfoHTC create_info = {
			XR_TYPE_PASSTHROUGH_CREATE_INFO_HTC,
			nullptr,
			XR_PASSTHROUGH_FORM_PLANAR_HTC,
		};
		const int32_t result = create_passthrough(session, &create_info, &passthrough_handle_);
		if (result != XR_SUCCESS) {
			passthrough_handle_ = 0;
			UtilityFunctions::printerr("xrCreatePassthroughHTC failed with result ", result);
			return;
		}

		layer_ = {
			XR_TYPE_COMPOSITION_LAYER_PASSTHROUGH_HTC,
			nullptr,
			XR_COMPOSITION_LAYER_BLEND_TEXTURE_SOURCE_ALPHA_BIT,
			0,
			passthrough_handle_,
			{
				XR_TYPE_PASSTHROUGH_COLOR_HTC,
				nullptr,
				1.0F,
			},
		};
		api->register_composition_layer_provider(this);
		available_.store(true);
		UtilityFunctions::print("VIVE XR passthrough handle created.");
	}

	void _on_session_destroyed() override {
		UtilityFunctions::print("HTC passthrough cleanup: session destroyed");
		available_.store(false);
		layer_enabled_.store(false);

		const Ref<OpenXRAPIExtension> api = get_openxr_api();
		if (api.is_valid()) {
			api->unregister_composition_layer_provider(this);
		}

		if (passthrough_handle_ == 0) {
			return;
		}
		if (api.is_valid()) {
			const auto destroy_passthrough = reinterpret_cast<PFN_xrDestroyPassthroughHTC>(
					api->get_instance_proc_addr("xrDestroyPassthroughHTC"));
			if (destroy_passthrough != nullptr) {
				const int32_t result = destroy_passthrough(passthrough_handle_);
				if (result != XR_SUCCESS) {
					UtilityFunctions::printerr("xrDestroyPassthroughHTC failed with result ", result);
				}
			}
		}
		passthrough_handle_ = 0;
		UtilityFunctions::print("HTC passthrough cleanup: handle released");
	}

	int32_t _get_composition_layer_count() override {
		return available_.load() && layer_enabled_.load() ? 1 : 0;
	}

	uint64_t _get_composition_layer(int32_t index) override {
		return index == 0 && available_.load() && layer_enabled_.load()
				? reinterpret_cast<uint64_t>(&layer_)
				: 0;
	}

	int32_t _get_composition_layer_order(int32_t) override {
		return -1;
	}

	bool is_available() const {
		return available_.load();
	}

	void set_enabled(bool enabled) {
		layer_enabled_.store(enabled && available_.load());
	}

protected:
	static void _bind_methods() {}

private:
	bool extension_enabled_ = false;
	uint64_t passthrough_handle_ = 0;
	XrCompositionLayerPassthroughHTC layer_ = {};
	std::atomic<bool> available_{ false };
	std::atomic<bool> layer_enabled_{ false };
};

HTCPassthroughExtension *passthrough_extension = nullptr;

} // namespace godot

class HTCPassthroughController : public Object {
	GDCLASS(HTCPassthroughController, Object)

public:
	bool is_available() const {
		return passthrough_extension != nullptr && passthrough_extension->is_available();
	}

	void set_enabled(bool enabled) {
		if (passthrough_extension != nullptr) {
			passthrough_extension->set_enabled(enabled);
		}
	}

protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("is_available"), &HTCPassthroughController::is_available);
		ClassDB::bind_method(D_METHOD("set_enabled", "enabled"), &HTCPassthroughController::set_enabled);
	}
};

HTCPassthroughController *passthrough_controller = nullptr;

void initialize_module(ModuleInitializationLevel level) {
	if (level == MODULE_INITIALIZATION_LEVEL_CORE) {
		if (Engine::get_singleton()->is_editor_hint()) {
			return;
		}

		GDREGISTER_CLASS(HTCPassthroughExtension);
		GDREGISTER_CLASS(HTCPassthroughController);
		passthrough_extension = memnew(HTCPassthroughExtension);
		passthrough_extension->register_extension_wrapper();
		passthrough_controller = memnew(HTCPassthroughController);
		Engine::get_singleton()->register_singleton("HTCPassthrough", passthrough_controller);
		return;
	}

}

void uninitialize_module(ModuleInitializationLevel level) {
	if (level != MODULE_INITIALIZATION_LEVEL_CORE) {
		return;
	}
	if (passthrough_extension == nullptr) {
		return;
	}

	UtilityFunctions::print("HTC passthrough cleanup: core terminator");
	Engine::get_singleton()->unregister_singleton("HTCPassthrough");
	memdelete(passthrough_controller);
	passthrough_controller = nullptr;
	// The registered OpenXR wrapper is owned for the process lifetime.
}

extern "C" {
GDExtensionBool GDE_EXPORT htc_passthrough_library_init(
		GDExtensionInterfaceGetProcAddress get_proc_address,
		GDExtensionClassLibraryPtr library,
		GDExtensionInitialization *initialization) {
	GDExtensionBinding::InitObject init_object(get_proc_address, library, initialization);
	init_object.register_initializer(initialize_module);
	init_object.register_terminator(uninitialize_module);
	init_object.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_CORE);
	return init_object.init();
}
}
