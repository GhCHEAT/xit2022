#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <os/log.h>
#import <mach-o/dyld.h>
#import <dispatch/dispatch.h>
#import <unistd.h>
#import <string.h>
#import <stdint.h>
#import <stdlib.h>
#import "hook.h"

#define TARGET_BUNDLE   @"com.projectsamel.ios"
#define MAX_HOOKS       512

// ---- Perillas de ajuste ----
static const float kHitboxScale  = 3.0f;   // radio de Capsule/Sphere (x3)
static const float kHeightScale  = 1.5f;   // alto de Capsule
static const float kBoxScale     = 2.0f;   // tamaño de BoxCollider
static const int   kLooseMatch   = 0;      // 1 = también engancha cualquier bool con "Hit" en el nombre
// ----------------------------

static void *gUnity = NULL;
static void *gOrigDummy = NULL;
static int   gHooked = 0;
static int   gHookedColliders = 0;
static bool  gReady = false;

// --- API IL2CPP ---
static void   *(*p_domain_get)(void);
static void  **(*p_domain_get_assemblies)(void *, size_t *);
static void   *(*p_assembly_get_image)(void *);
static const char *(*p_image_get_name)(void *);
static size_t  (*p_image_get_class_count)(void *);
static void   *(*p_image_get_class)(void *, uint32_t);
static void   *(*p_class_get_methods)(void *, void **);
static const char *(*p_method_get_name)(void *);
static void   *(*p_method_get_return_type)(void *);
static char   *(*p_type_get_name)(void *);
static void   *(*p_method_get_pointer)(void *);
static void   *(*p_thread_attach)(void *);
static void   *(*p_class_from_name)(void *, const char *, const char *);
static void   *(*p_class_get_method_from_name)(void *, const char *, int);

// Nombres que delatan un registro de impacto
static const char *kHitNames[] = {
    "RegisterHit", "OnHit", "HitTest", "CheckHit", "IsHit",
    "HitRegister", "BulletHit", "OnBulletHit", "CheckHitBox",
    "HitCheck", "RegisterHitInfo", "OnHitRegister",
    "RegisterDamage", "OnDamage", "CheckDamage"
};

typedef struct { float x, y, z; } V3;

// ---------- Carga de UnityFramework ----------

static void *find_module(const char *needle) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *n = _dyld_get_image_name(i);
        if (n && strstr(n, needle))
            return (void *)((intptr_t)_dyld_get_image_header(i) +
                            _dyld_get_image_vmaddr_slide(i));
    }
    return NULL;
}

static void *open_unity(void) {
    const char *paths[] = {
        "@rpath/UnityFramework.framework/UnityFramework",
        "UnityFramework.framework/UnityFramework",
        NULL
    };
    for (int i = 0; paths[i]; i++) {
        void *h = dlopen(paths[i], RTLD_NOLOAD);
        if (h) return h;
    }
    for (int i = 0; paths[i]; i++) {
        void *h = dlopen(paths[i], RTLD_NOW);
        if (h) return h;
    }
    // ultimo recurso: cabecera ya mapeada
    return find_module("UnityFramework");
}

#define RESOLVE(n) do { *(void **)(&p_##n) = dlsym(gUnity, "il2cpp_" #n); } while (0)

static bool resolve_api(void) {
    if (p_domain_get) return true;
    gUnity = open_unity();
    if (!gUnity) return false;

    RESOLVE(domain_get);
    RESOLVE(domain_get_assemblies);
    RESOLVE(assembly_get_image);
    RESOLVE(image_get_name);
    RESOLVE(image_get_class_count);
    RESOLVE(image_get_class);
    RESOLVE(class_get_methods);
    RESOLVE(method_get_name);
    RESOLVE(method_get_return_type);
    RESOLVE(type_get_name);
    RESOLVE(method_get_pointer);
    RESOLVE(thread_attach);
    RESOLVE(class_from_name);
    RESOLVE(class_get_method_from_name);
#undef RESOLVE

    return p_domain_get && p_domain_get_assemblies && p_class_get_methods &&
           p_method_get_pointer && p_image_get_class;
}

// ---------- Hit registration ----------

// Devuelve siempre true: marcador rojo en cualquier impacto.
// El ABI de arm64 aguanta aridad distinta sin problema.
static bool hook_hit(void *a, void *b, void *c, void *d, void *e) {
    return true;
}

static bool name_matches(const char *n) {
    if (!n) return false;
    for (size_t i = 0; i < sizeof(kHitNames) / sizeof(*kHitNames); i++)
        if (strcmp(n, kHitNames[i]) == 0) return true;
    if (kLooseMatch && strstr(n, "Hit")) return true;
    return false;
}

static void scan_image(void *image) {
    if (!p_image_get_class_count || !p_image_get_class) return;
    size_t cc = p_image_get_class_count(image);
    for (size_t i = 0; i < cc && gHooked < MAX_HOOKS; i++) {
        void *klass = p_image_get_class(image, (uint32_t)i);
        if (!klass) continue;
        void *iter = NULL, *method = NULL;
        while ((method = p_class_get_methods(klass, &iter)) && gHooked < MAX_HOOKS) {
            const char *mn = p_method_get_name(method);
            if (!name_matches(mn)) continue;

            void *rt = p_method_get_return_type(method);
            if (!rt) continue;
            char *tn = p_type_get_name(rt);
            bool isBool = (tn && strcmp(tn, "System.Boolean") == 0);
            if (tn) free(tn);
            if (!isBool) continue;

            void *ptr = p_method_get_pointer(method);
            if (!ptr) continue;

            if (vn_hook(ptr, (void *)hook_hit, &gOrigDummy)) {
                gHooked++;
                os_log(OS_LOG_DEFAULT, "[ffsamel] hooked %{public}s", mn);
            }
        }
    }
}

// ---------- Hitbox real ----------
// Enganchamos los SETTERS: la física lee el valor nativo, no el getter.

static float (*gOrigCapsuleRadius)(void *);
static float (*gOrigCapsuleHeight)(void *);
static float (*gOrigSphereRadius)(void *);
static void  (*gOrigBoxSize)(void *, V3);

static float hook_capsule_radius(void *self) {
    return gOrigCapsuleRadius ? gOrigCapsuleRadius(self) * kHitboxScale : kHitboxScale;
}
static float hook_capsule_height(void *self) {
    return gOrigCapsuleHeight ? gOrigCapsuleHeight(self) * kHeightScale : kHeightScale;
}
static float hook_sphere_radius(void *self) {
    return gOrigSphereRadius ? gOrigSphereRadius(self) * kHitboxScale : kHitboxScale;
}

// Se llama cada vez que el juego fija un radio -> queda inflado de verdad
static void hook_set_capsule_radius(void *self, float r) {
    if (gOrigCapsuleRadius) gOrigCapsuleRadius(self);
    void *m = p_class_get_method_from_name ? NULL : NULL;
    (void)m;
    // llamamos al setter original con el valor escalado
    static void (*setter)(void *, float) = NULL;
    if (!setter) setter = (void (*)(void *, float))gSetCapsuleRadius;
    if (setter) setter(self, r * kHitboxScale);
}

// punteros a los setters reales (rellenados en inflate_colliders)
static void *gSetCapsuleRadius = NULL;
static void *gSetCapsuleHeight = NULL;
static void *gSetSphereRadius  = NULL;
static void *gSetBoxSize       = NULL;

static void hook_set_capsule_height(void *self, float h) {
    if (gSetCapsuleHeight)
        ((void (*)(void *, float))gSetCapsuleHeight)(self, h * kHeightScale);
}

static void hook_set_sphere_radius(void *self, float r) {
    if (gSetSphereRadius)
        ((void (*)(void *, float))gSetSphereRadius)(self, r * kHitboxScale);
}

static void hook_set_box_size(void *self, V3 s) {
    if (gSetBoxSize) {
        V3 n = { s.x * kBoxScale, s.y * kBoxScale, s.z * kBoxScale };
        ((void (*)(void *, V3))gSetBoxSize)(self, n);
    }
}

static void inflate_image(const char *needle) {
    if (!p_domain_get || !p_domain_get_assemblies) return;
    void *domain = p_domain_get();
    if (!domain) return;

    size_t ac = 0;
    void **asms = p_domain_get_assemblies(domain, &ac);
    for (size_t i = 0; i < ac; i++) {
        void *img = p_assembly_get_image(asms[i]);
        const char *in = p_image_get_name(img);
        if (!in || !strstr(in, needle)) continue;

        const char *cls[] = { "CapsuleCollider", "SphereCollider", "BoxCollider" };
        for (int k = 0; k < 3; k++) {
            void *klass = p_class_from_name(img, "UnityEngine", cls[k]);
            if (!klass) continue;

            void *mR = p_class_get_method_from_name(klass, "set_radius", 1);
            void *mH = p_class_get_method_from_name(klass, "set_height", 1);
            void *mS = p_class_get_method_from_name(klass, "set_size", 1);

            if (k == 0 && mR) {
                gSetCapsuleRadius = p_method_get_pointer(mR);
                if (gSetCapsuleRadius &&
                    vn_hook(gSetCapsuleRadius, (void *)hook_set_capsule_radius, (void **)&gOrigCapsuleRadius))
                    gHookedColliders++;
                if (mH) {
                    gSetCapsuleHeight = p_method_get_pointer(mH);
                    if (gSetCapsuleHeight &&
                        vn_hook(gSetCapsuleHeight, (void *)hook_set_capsule_height, (void **)&gOrigCapsuleHeight))
                        gHookedColliders++;
                }
            } else if (k == 1 && mR) {
                gSetSphereRadius = p_method_get_pointer(mR);
                if (gSetSphereRadius &&
                    vn_hook(gSetSphereRadius, (void *)hook_set_sphere_radius, (void **)&gOrigSphereRadius))
                    gHookedColliders++;
            } else if (k == 2 && mS) {
                gSetBoxSize = p_method_get_pointer(mS);
                if (gSetBoxSize &&
                    vn_hook(gSetBoxSize, (void *)hook_set_box_size, (void **)&gOrigBoxSize))
                    gHookedColliders++;
            }
        }
        os_log(OS_LOG_DEFAULT, "[ffsamel] colliders enganchados: %d", gHookedColliders);
        return;
    }
}

// ---------- Hilo de trabajo ----------

static void worker(void) {
    @autoreleasepool {
        for (int i = 0; i < 160; i++) {
            if (resolve_api()) break;
            usleep(250000);
        }
        if (!p_domain_get) {
            os_log(OS_LOG_DEFAULT, "[ffsamel] UnityFramework no encontrado");
            return;
        }

        // esperamos a que il2cpp_init termine y exista dominio
        void *domain = NULL;
        for (int i = 0; i < 80 && !domain; i++) {
            domain = p_domain_get();
            if (!domain) usleep(250000);
        }
        if (!domain) {
            os_log(OS_LOG_DEFAULT, "[ffsamel] sin dominio il2cpp");
            return;
        }
        if (p_thread_attach) p_thread_attach(domain);

        size_t ac = 0;
        void **asms = p_domain_get_assemblies(domain, &ac);
        for (size_t i = 0; i < ac; i++) {
            void *img = p_assembly_get_image(asms[i]);
            const char *n = p_image_get_name(img);
            if (!n) continue;
            if (strstr(n, "Assembly-CSharp")) scan_image(img);
        }

        // reintentamos por si PhysicsModule aun no esta cargado
        for (int i = 0; i < 60 && gHookedColliders == 0; i++) {
            inflate_image("PhysicsModule");
            if (gHookedColliders == 0) usleep(500000);
        }

        gReady = true;
        os_log(OS_LOG_DEFAULT, "[ffsamel] listo: %d hooks, %d colliders", gHooked, gHookedColliders);
    }
}

__attribute__((constructor)) static void init(void) {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:TARGET_BUNDLE]) return;
    if (gReady) return;
    os_log(OS_LOG_DEFAULT, "[ffsamel] cargado en %{public}@", bid);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ worker(); });
}
