// Minimal macOS GDExtension for Polyglot Pet Runtime.
//
// Godot's stock macOS DisplayServer unconditionally calls
// `[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular]` during
// startup, creating a separate Dock icon, Cmd+Tab entry, and menu bar even when
// launched from an `LSUIElement=true` wrapper bundle.
//
// Loaded on-demand via `GDExtensionManager.load_extension()` ONLY on macOS
// runtime launches (skipped in `--editor`, `--headless`, or `--pet-show-dock`),
// this extension switches the running pet process to
// `NSApplicationActivationPolicyAccessory` so it floats seamlessly alongside
// Polyglot across Spaces without cluttering the Dock.

#import <Cocoa/Cocoa.h>
#import <stdint.h>

typedef enum {
	GDEXTENSION_INITIALIZATION_CORE = 0,
	GDEXTENSION_INITIALIZATION_SERVERS = 1,
	GDEXTENSION_INITIALIZATION_SCENE = 2,
	GDEXTENSION_INITIALIZATION_EDITOR = 3,
} GDExtensionInitializationLevel;

typedef void (*GDExtensionInitializeCallback)(void *userdata, GDExtensionInitializationLevel p_level);
typedef void (*GDExtensionDeinitializeCallback)(void *userdata, GDExtensionInitializationLevel p_level);

typedef struct {
	GDExtensionInitializationLevel minimum_initialization_level;
	void *userdata;
	GDExtensionInitializeCallback initialize;
	GDExtensionDeinitializeCallback deinitialize;
} GDExtensionInitialization;

typedef uint8_t GDExtensionBool;

static BOOL should_skip_accessory_policy(void) {
	NSArray<NSString *> *args = [[NSProcessInfo processInfo] arguments];
	for (NSString *arg in args) {
		if ([arg isEqualToString:@"--editor"] ||
		    [arg isEqualToString:@"-e"] ||
		    [arg isEqualToString:@"--headless"] ||
		    [arg isEqualToString:@"--pet-show-dock"]) {
			return YES;
		}
	}
	return NO;
}

@interface PetMacOSAccessoryObserver : NSObject
@end

static void apply_accessory_policy_on_main(void);

@implementation PetMacOSAccessoryObserver
- (void)onAppLifecycle:(NSNotification *)note {
	(void)note;
	dispatch_async(dispatch_get_main_queue(), ^{
		apply_accessory_policy_on_main();
	});
}
@end

static PetMacOSAccessoryObserver *g_observer = nil;

static void apply_accessory_policy_on_main(void) {
	if (NSApp == nil || should_skip_accessory_policy()) {
		return;
	}
	if ([NSApp activationPolicy] != NSApplicationActivationPolicyAccessory) {
		BOOL ok = [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
		fprintf(stdout, "[PolyglotPet] macOS accessory policy applied=%d policy=%ld windows=%lu\n",
			ok ? 1 : 0, (long)[NSApp activationPolicy], (unsigned long)[[NSApp windows] count]);
		fflush(stdout);
	}
	NSWindowCollectionBehavior behavior =
		NSWindowCollectionBehaviorCanJoinAllSpaces |
		NSWindowCollectionBehaviorFullScreenAuxiliary |
		NSWindowCollectionBehaviorStationary;
	for (NSWindow *win in [NSApp windows]) {
		win.collectionBehavior |= behavior;
	}
}

static void schedule_apply_once(void) {
	if (should_skip_accessory_policy()) {
		return;
	}
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		g_observer = [PetMacOSAccessoryObserver new];
		NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
		[nc addObserver:g_observer
			selector:@selector(onAppLifecycle:)
			name:NSApplicationDidFinishLaunchingNotification
			object:nil];
		[nc addObserver:g_observer
			selector:@selector(onAppLifecycle:)
			name:NSApplicationDidBecomeActiveNotification
			object:nil];
		[nc addObserver:g_observer
			selector:@selector(onAppLifecycle:)
			name:NSWindowDidBecomeKeyNotification
			object:nil];
		if ([NSThread isMainThread]) {
			apply_accessory_policy_on_main();
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			apply_accessory_policy_on_main();
		});
	});
}

static void initialize_pet_macos_accessory(void *userdata, GDExtensionInitializationLevel p_level) {
	(void)userdata;
	if (p_level != GDEXTENSION_INITIALIZATION_SCENE) {
		return;
	}
	schedule_apply_once();
}

static void deinitialize_pet_macos_accessory(void *userdata, GDExtensionInitializationLevel p_level) {
	(void)userdata;
	(void)p_level;
}

__attribute__((visibility("default")))
GDExtensionBool pet_macos_accessory_init(
	void *p_get_proc_address,
	void *p_library,
	GDExtensionInitialization *r_initialization
) {
	(void)p_get_proc_address;
	(void)p_library;
	if (r_initialization == NULL) {
		return 0;
	}
	r_initialization->minimum_initialization_level = GDEXTENSION_INITIALIZATION_SCENE;
	r_initialization->userdata = NULL;
	r_initialization->initialize = initialize_pet_macos_accessory;
	r_initialization->deinitialize = deinitialize_pet_macos_accessory;
	// Also schedule here so dynamic GDExtensionManager.load_extension() from _ready()
	// applies immediately even though startup SCENE init already completed.
	schedule_apply_once();
	return 1;
}
