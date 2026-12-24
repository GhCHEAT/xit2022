#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <os/log.h>
#import <mach-o/dyld.h>
#import "hook.h"

#define TARGET_BUNDLE @"com.projectsamel.ios"
#define MAX_HOOKS 512

static void *gUnity = NULL;
static void *gOrigDummy = NULL;
static int   gHooked = 0;

// --- API IL2CPP (resuelta con dlsym sobre UnityFramework) ---
static void *(*i_domain_get)(void);
static void **(*i_domain_get_assemblies)(void *, size_t *);
static void *(*i_assembly_get_image)(void *);
static const char *(*i_image_get_name)(void *);
static uint32_t (*i_image_get_class_count)(void *);
static void *(*i_image_get_class)(void *, uint32_t);
static void *(*i_class_get_methods)(void *, void **);
static const char *(*i_method_get_name)(void *);
static void *(*i_method_get_return_type)(void *);
static char *(*i_type_get_name)(void *);
static void *(*i_method_get_pointer)(void *);
static void *(*i_thread_attach)(void *);
static void *(*i_class_from_name)(void *, const char *, const char *);
static void *(*i_class_get_method_from_name)(void *, const char *, int);

// Nombres que delatan un registro de impacto
static const char *kHitNames[] = {
    "RegisterHit", "OnHit", "HitTest", "CheckHit", "IsHit",
    "HitRegister", "BulletHit", "OnBulletHit", "CheckHitBox",
    "HitCheck", "RegisterHitInfo", "OnHitRegister"
};

static void *find_module(const char *needle) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *n = _dyld_get_image_name(i);
        if (n && strstr(n, needle))
            return (void *)((intptr_t)_dyld_get_image_header(i) +
                            _dyld_get_image_vmaddr_slide(i));
    }
    return NULL;
}

static bool resolve_api(void) {
    gUnity = find_module("UnityFramework");
    if (!gUnity) return false;
#define R(x) *(void **)(&x) = dlsym(gUnity, #x)
    R(i_domain_get); R(i_domain_get_assemblies); R(i_assembly_get_image);
    R(i_image_get_name); R(i_image_get_class_count); R(i_image_get_class);
    R(i_class_get_methods); R(i_method_get_name); R(i_method_get_return_type);
    R(i_type_get_name); R(i_method_get_pointer); R(i_thread_attach);
    R(i_class_from_name); R(i_class_get_method_from_name);
#undef R
    return i_domain_get && i_class_get_methods && i_method_get_pointer;
}

// Devuelve siempre true: marcador rojo en cualquier impacto
static bool hook_hit(void *a, void *b, void *c, void *d, void *e) {
    return true;
}

// Hitbox inflada x3
static float (*gOrigRadius)(void *);
static float hook_radius(void *self) {
    return gOrigRadius(self) * 3.0f;
}

static bool name_matches(const char *n) {
    for (size_t i = 0; i < sizeof(kHitNames) / sizeof(*kHitNames); i++)
        if (strcmp(n, kHitNames[i]) == 0) return true;
    return false;
}

static void scan_image(void *image) {
    uint32_t cc = i_image_get_class_count(image);
    for (uint32_t i = 0; i < cc && gHooked < MAX_HOOKS; i++) {
        void *klass = i_image_get_class(image, i);
        if (!klass) continue;
        void *iter = NULL, *method;
        while ((method = i_class_get_methods(klass, &iter)) && gHooked < MAX_HOOKS) {
            const char *mn = i_method_get_name(method);
            if (!mn || !name_matches(mn)) continue;

            void *rt = i_method_get_return_type(method);
            if (!rt) continue;
            char *tn = i_type_get_name(rt);
            if (!tn || strcmp(tn, "System.Boolean") != 0) continue;

            void *ptr = i_method_get_pointer(method);
            if (!ptr) continue;

            if (vn_hook(ptr, (void *)hook_hit, &gOrigDummy)) {
                gHooked++;
                os_log(OS_LOG_DEFAULT, "[ffsamel] hooked %{public}s", mn);
            }
        }
    }
}

static void inflate_colliders(void) {
    const char *mods[] = { "UnityEngine.PhysicsModule.dll", NULL };
    size_t ac = 0;
    void **asms = i_domain_get_assemblies(i_domain_get(), &ac);
    for (size_t i = 0; i < ac; i++) {
        void *img = i_assembly_get_image(asms[i]);
        const char *in = i_image_get_name(img);
        if (!in || !strstr(in, "PhysicsModule")) continue;
        (void)mods;
        const char *cls[] = { "CapsuleCollider", "SphereCollider" };
        for (int k = 0; k < 2; k++) {
            void *klass = i_class_from_name(img, "UnityEngine", cls[k]);
            if (!klass) continue;
            void *m = i_class_get_method_from_name(klass, "get_radius", 0);
            if (!m) continue;
            void *ptr = i_method_get_pointer(m);
            if (ptr && vn_hook(ptr, (void *)hook_radius, (void **)&gOrigRadius))
                os_log(OS_LOG_DEFAULT, "[ffsamel] radius hooked %{public}s", cls[k]);
        }
    }
}

static void worker(void) {
    for (int i = 0; i < 120; i++) {
        if (resolve_api()) break;
        usleep(250000);
    }
    if (!gUnity || !i_domain_get) return;

    sleep(4); // dejamos que il2cpp_init termine
    void *domain = i_domain_get();
    if (!domain) return;
    i_thread_attach(domain);

    size_t ac = 0;
    void **asms = i_domain_get_assemblies(domain, &ac);
    for (size_t i = 0; i < ac; i++) {
        void *img = i_assembly_get_image(asms[i]);
        const char *n = i_image_get_name(img);
        if (n && strstr(n, "Assembly-CSharp")) scan_image(img);
    }
    inflate_colliders();

    os_log(OS_LOG_DEFAULT, "[ffsamel] listo, %d hooks", gHooked);
}

__attribute__((constructor)) static void init(void) {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:TARGET_BUNDLE]) return;
    os_log(OS_LOG_DEFAULT, "[ffsamel] cargado en %{public}@", bid);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ worker(); });
}
