#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <os/log.h>
#import <mach-o/dyld.h>
#import <dispatch/dispatch.h>
#import <unistd.h>
#import <string.h>
#import <stdint.h>
#import <stdlib.h>
#import <math.h>
#import <time.h>
#import "hook.h"
#import "samel.h"

#define ENABLE_HIT_FORCE        1
#define ENABLE_COLLIDER_INFLATE 1
#define LOOSE_MATCH             0

static const float kHitboxScale = 3.0f;
static const float kHeightScale = 1.5f;
static const float kBoxScale    = 2.0f;

static const float kMaxDist   = 220.0f;
static const float kMinDot    = 0.45f;
static const float kSmooth    = 0.25f;
static const int   kTickUs    = 11000;
static const float kFovRatio  = 0.92f;
#define MAX_HOOKS 512

static void *gHandle = NULL;
static int gHits = 0, gColliders = 0;
static volatile bool gAim = false, gAimReady = false, gStarted = false;
static volatile int gMode = 0;
static volatile int64_t gAimStamp = 0;
static void *gCam = NULL;
static float gFovMax = 0.0f;

static void   *(*p_domain_get)(void);
static void  **(*p_domain_get_assemblies)(void *, size_t *);
static void   *(*p_assembly_get_image)(void *);
static const char *(*p_image_get_name)(void *);
static size_t  (*p_image_get_class_count)(void *);
static void   *(*p_image_get_class)(void *, uint32_t);
static void   *(*p_class_get_methods)(void *, void **);
static const char *(*p_class_get_name)(void *);
static const char *(*p_method_get_name)(void *);
static uint32_t(*p_method_get_param_count)(void *);
static void   *(*p_method_get_param)(void *, uint32_t);
static void   *(*p_method_get_return_type)(void *);
static char   *(*p_type_get_name)(void *);
static void   *(*p_method_get_pointer)(void *);
static void   *(*p_thread_attach)(void *);
static void   *(*p_class_from_name)(void *, const char *, const char *);
static void   *(*p_class_get_method_from_name)(void *, const char *, int);

typedef struct { float x, y, z; } V3;
typedef struct { float x, y, z, w; } Quat;

static const char *kStrongNames[] = {
    "RegisterHit", "OnBulletHit", "RegisterHitInfo", "OnHitRegister",
    "CheckHitBox", "HitRegister", "BulletHit", "RegisterDamage",
    "OnServerHit", "ServerHit", "RegisterBulletHit"
};
static const char *kWeakNames[] = {
    "OnHit", "CheckHit", "IsHit", "HitTest", "OnDamage", "CheckDamage"
};
static const char *kClassHints[] = {
    "Hit", "Bullet", "Damage", "Weapon", "Gun", "Shoot", "Fire",
    "Target", "Player", "Aim", "Ballistic", "Impact"
};
static const char *kAimNames[] = {
    "OnAim", "AimStart", "OnAimStart", "SetAiming", "StartAiming",
    "OnScopeIn", "OnBeginAim", "AimBegin", "OnAimingStart"
};
static const char *kAimClassHints[] = {
    "Aim", "Scope", "Weapon", "Player", "Gun", "Fire", "Shoot", "Input", "Control"
};

static bool contains_any(const char *s, const char **l, size_t n) {
    if (!s) return false;
    for (size_t i = 0; i < n; i++) if (strstr(s, l[i])) return true;
    return false;
}

static int64_t now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static void *open_unity(void) {
    const char *p[] = {
        "@rpath/UnityFramework.framework/UnityFramework",
        "UnityFramework.framework/UnityFramework", NULL };
    for (int i = 0; p[i]; i++) { void *h = dlopen(p[i], RTLD_NOLOAD); if (h) return h; }
    for (int i = 0; p[i]; i++) { void *h = dlopen(p[i], RTLD_NOW); if (h) return h; }
    return NULL;
}

static void *sym(const char *n) {
    void *f = NULL;
    if (gHandle) f = dlsym(gHandle, n);
    if (!f) f = dlsym(RTLD_DEFAULT, n);
    return f;
}

#define R(n) do { *(void **)(&p_##n) = sym("il2cpp_" #n); } while (0)

static bool resolve_api(void) {
    if (p_domain_get) return true;
    gHandle = open_unity();
    R(domain_get); R(domain_get_assemblies); R(assembly_get_image);
    R(image_get_name); R(image_get_class_count); R(image_get_class);
    R(class_get_methods); R(class_get_name); R(method_get_name);
    R(method_get_param_count); R(method_get_param); R(method_get_return_type);
    R(type_get_name); R(method_get_pointer); R(thread_attach);
    R(class_from_name); R(class_get_method_from_name);
    return p_domain_get && p_domain_get_assemblies && p_assembly_get_image &&
           p_image_get_name && p_image_get_class && p_class_get_methods &&
           p_class_get_name && p_method_get_name && p_method_get_pointer &&
           p_type_get_name && p_class_from_name && p_class_get_method_from_name;
}

static bool is_bool_method(void *m) {
    if (!m || !p_method_get_return_type || !p_type_get_name) return false;
    void *rt = p_method_get_return_type(m);
    if (!rt) return false;
    char *tn = p_type_get_name(rt);
    bool ok = tn && strcmp(tn, "System.Boolean") == 0;
    if (tn) free(tn);
    return ok;
}

static void *find_image(const char *needle) {
    if (!p_domain_get || !p_domain_get_assemblies) return NULL;
    void *domain = p_domain_get();
    if (!domain) return NULL;
    size_t ac = 0;
    void **asms = p_domain_get_assemblies(domain, &ac);
    if (!asms) return NULL;
    for (size_t i = 0; i < ac; i++) {
        void *img = p_assembly_get_image(asms[i]);
        if (!img) continue;
        const char *n = p_image_get_name(img);
        if (n && strstr(n, needle)) return img;
    }
    return NULL;
}

// ---------- rojo ----------
static bool hook_hit(void *a, void *b, void *c, void *d, void *e) {
    (void)a; (void)b; (void)c; (void)d; (void)e;
    return true;
}

static void scan_image(void *image) {
    if (!image || !p_image_get_class_count || !p_image_get_class) return;
    size_t cc = p_image_get_class_count(image);
    for (size_t i = 0; i < cc && gHits < MAX_HOOKS; i++) {
        void *klass = p_image_get_class(image, (uint32_t)i);
        if (!klass) continue;
        const char *cn = p_class_get_name(klass);
        bool classOk = contains_any(cn, kClassHints, sizeof(kClassHints) / sizeof(*kClassHints));

        void *iter = NULL, *m = NULL;
        while ((m = p_class_get_methods(klass, &iter)) && gHits < MAX_HOOKS) {
            const char *mn = p_method_get_name(m);
            if (!mn) continue;
            bool strong = contains_any(mn, kStrongNames, sizeof(kStrongNames) / sizeof(*kStrongNames));
            bool weak = classOk && contains_any(mn, kWeakNames, sizeof(kWeakNames) / sizeof(*kWeakNames));
            if (!strong && !weak && !(LOOSE_MATCH && strstr(mn, "Hit"))) continue;
            if (p_method_get_param_count && p_method_get_param_count(m) == 0) continue;
            if (!is_bool_method(m)) continue;
            if (vn_hook(p_method_get_pointer(m), (void *)hook_hit, NULL)) {
                gHits++;
                os_log(OS_LOG_DEFAULT, "[samel] rojo %{public}s::%{public}s", cn ?: "?", mn);
            }
        }
    }
}

// ---------- marca de apuntado ----------
static bool hook_aim(void *a, void *b) {
    (void)a; (void)b;
    gAimStamp = now_ms();
    return true;
}

static void scan_aim(void *image) {
    if (!image || !p_image_get_class_count || !p_image_get_class) return;
    size_t cc = p_image_get_class_count(image);
    for (size_t i = 0; i < cc; i++) {
        void *klass = p_image_get_class(image, (uint32_t)i);
        if (!klass) continue;
        const char *cn = p_class_get_name(klass);
        if (!contains_any(cn, kAimClassHints, sizeof(kAimClassHints) / sizeof(*kAimClassHints)))
            continue;
        void *iter = NULL, *m = NULL;
        while ((m = p_class_get_methods(klass, &iter))) {
            const char *mn = p_method_get_name(m);
            if (!contains_any(mn, kAimNames, sizeof(kAimNames) / sizeof(*kAimNames))) continue;
            uint32_t pc = p_method_get_param_count ? p_method_get_param_count(m) : 0;
            if (pc > 1) continue;
            if (vn_hook(p_method_get_pointer(m), (void *)hook_aim, NULL))
                os_log(OS_LOG_DEFAULT, "[samel] aim %{public}s::%{public}s", cn ?: "?", mn);
        }
    }
}

// ---------- hitbox ----------
static void (*gOSetCapR)(void *, float), (*gOSetCapH)(void *, float);
static void (*gOSetSphR)(void *, float), (*gOSetBox)(void *, V3);
static float (*gOCapR)(void *), (*gOCapH)(void *), (*gOSphR)(void *);

static void h_capR(void *s, float r) { if (gOSetCapR) gOSetCapR(s, r * kHitboxScale); }
static void h_capH(void *s, float h) { if (gOSetCapH) gOSetCapH(s, h * kHeightScale); }
static void h_sphR(void *s, float r) { if (gOSetSphR) gOSetSphR(s, r * kHitboxScale); }
static void h_box(void *s, V3 v) {
    if (gOSetBox) { V3 n = { v.x * kBoxScale, v.y * kBoxScale, v.z * kBoxScale }; gOSetBox(s, n); }
}
static float h_getCapR(void *s) { return gOCapR ? gOCapR(s) * kHitboxScale : kHitboxScale; }
static float h_getCapH(void *s) { return gOCapH ? gOCapH(s) * kHeightScale : kHeightScale; }
static float h_getSphR(void *s) { return gOSphR ? gOSphR(s) * kHitboxScale : kHitboxScale; }

static void hook_colliders(void) {
    void *img = find_image("PhysicsModule");
    if (!img) return;
    const char *t[] = { "CapsuleCollider", "SphereCollider", "BoxCollider" };
    for (int k = 0; k < 3; k++) {
        void *klass = p_class_from_name(img, "UnityEngine", t[k]);
        if (!klass) continue;
        if (k == 0) {
            gOSetCapR = p_method_get_pointer(p_class_get_method_from_name(klass, "set_radius", 1));
            gOSetCapH = p_method_get_pointer(p_class_get_method_from_name(klass, "set_height", 1));
            gOCapR    = p_method_get_pointer(p_class_get_method_from_name(klass, "get_radius", 0));
            gOCapH    = p_method_get_pointer(p_class_get_method_from_name(klass, "get_height", 0));
            if (vn_hook(gOSetCapR, (void *)h_capR, NULL)) gColliders++;
            if (vn_hook(gOSetCapH, (void *)h_capH, NULL)) gColliders++;
            vn_hook(gOCapR, (void *)h_getCapR, NULL);
            vn_hook(gOCapH, (void *)h_getCapH, NULL);
        } else if (k == 1) {
            gOSetSphR = p_method_get_pointer(p_class_get_method_from_name(klass, "set_radius", 1));
            gOSphR    = p_method_get_pointer(p_class_get_method_from_name(klass, "get_radius", 0));
            if (vn_hook(gOSetSphR, (void *)h_sphR, NULL)) gColliders++;
            vn_hook(gOSphR, (void *)h_getSphR, NULL);
        } else {
            gOSetBox = p_method_get_pointer(p_class_get_method_from_name(klass, "set_size", 1));
            if (vn_hook(gOSetBox, (void *)h_box, NULL)) gColliders++;
        }
    }
    os_log(OS_LOG_DEFAULT, "[samel] colliders %d", gColliders);
}

// ---------- mirandinha ----------
static void *gGetMain, *gGetTransform, *gGetPos, *gGetFwd, *gGetRot, *gSetRot, *gLookRot, *gSlerp, *gRay5, *gGetFov;

static bool param_is(void *m, uint32_t i, const char *needle) {
    if (!m || !p_method_get_param || !p_type_get_name) return false;
    void *t = p_method_get_param(m, i);
    if (!t) return false;
    char *tn = p_type_get_name(t);
    bool ok = tn && strstr(tn, needle);
    if (tn) free(tn);
    return ok;
}

static bool resolve_aim(void) {
    void *img = find_image("CoreModule");
    if (!img) return false;

    void *camK = p_class_from_name(img, "UnityEngine", "Camera");
    void *cmpK = p_class_from_name(img, "UnityEngine", "Component");
    void *trK  = p_class_from_name(img, "UnityEngine", "Transform");
    void *qK   = p_class_from_name(img, "UnityEngine", "Quaternion");
    void *phK  = p_class_from_name(img, "UnityEngine", "Physics");
    if (!camK || !cmpK || !trK || !qK || !phK) return false;

    gGetMain = p_method_get_pointer(p_class_get_method_from_name(camK, "get_main", 0));
    gGetFov  = p_method_get_pointer(p_class_get_method_from_name(camK, "get_fieldOfView", 0));
    gGetTransform = p_method_get_pointer(p_class_get_method_from_name(cmpK, "get_transform", 0));
    gGetPos = p_method_get_pointer(p_class_get_method_from_name(trK, "get_position", 0));
    gGetFwd = p_method_get_pointer(p_class_get_method_from_name(trK, "get_forward", 0));
    gGetRot = p_method_get_pointer(p_class_get_method_from_name(trK, "get_rotation", 0));
    gSetRot = p_method_get_pointer(p_class_get_method_from_name(trK, "set_rotation", 1));
    gLookRot = p_method_get_pointer(p_class_get_method_from_name(qK, "LookRotation", 2));
    gSlerp = p_method_get_pointer(p_class_get_method_from_name(qK, "Slerp", 3));

    if (!p_class_get_methods || !p_method_get_name) return false;

    void *iter = NULL, *m = NULL;
    while ((m = p_class_get_methods(phK, &iter))) {
        const char *mn = p_method_get_name(m);
        if (!mn || strcmp(mn, "Raycast") != 0) continue;
        uint32_t pc = p_method_get_param_count ? p_method_get_param_count(m) : 0;
        if (pc != 5) continue;
        if (!is_bool_method(m)) continue;
        if (!param_is(m, 0, "Vector3") || !param_is(m, 1, "Vector3")) continue;
        if (!param_is(m, 2, "RaycastHit")) continue;
        gRay5 = p_method_get_pointer(m);
        break;
    }
    return gGetMain && gGetTransform && gGetPos && gGetFwd && gSetRot &&
           gLookRot && gSlerp && gRay5;
}

static void *get_cam(void) {
    if (!gGetMain) return NULL;
    void *c = ((void *(*)(void))gGetMain)();
    if (c) gCam = c;
    return gCam;
}

static bool aiming_now(void) {
    if (gMode == 1) return true;
    if (gAimStamp && now_ms() - gAimStamp < 500) return true;
    if (!gGetFov || !gCam) return true;
    float f = ((float (*)(void *))gGetFov)(gCam);
    if (f <= 0.0f) return true;
    if (f > gFovMax) gFovMax = f;
    if (gFovMax < 1.0f) return true;
    return f < gFovMax * kFovRatio;
}

static void aim_step(void) {
    if (!gAimReady) return;
    void *cam = get_cam();
    if (!cam) return;
    if (!aiming_now()) return;

    void *tr = ((void *(*)(void *))gGetTransform)(cam);
    if (!tr) return;

    V3 o = ((V3 (*)(void *))gGetPos)(tr);
    V3 f = ((V3 (*)(void *))gGetFwd)(tr);

    uint8_t buf[192];
    if (!((bool (*)(V3, V3, void *, float, int))gRay5)(o, f, buf, kMaxDist, -1)) return;

    V3 pt  = *(V3 *)buf;
    V3 nrm = *(V3 *)(buf + 12);
    if (nrm.y > 0.85f && nrm.y < 1.01f) return;

    V3 d = { pt.x - o.x, pt.y - o.y, pt.z - o.z };
    float len = sqrtf(d.x * d.x + d.y * d.y + d.z * d.z);
    if (len < 1.0f) return;
    d.x /= len; d.y /= len; d.z /= len;
    if (f.x * d.x + f.y * d.y + f.z * d.z < kMinDot) return;

    V3 up = { 0, 1, 0 };
    Quat cur = ((Quat (*)(void *))gGetRot)(tr);
    Quat tgt = ((Quat (*)(V3, V3))gLookRot)(d, up);
    Quat nq  = ((Quat (*)(Quat, Quat, float))gSlerp)(cur, tgt, kSmooth);
    ((void (*)(void *, Quat))gSetRot)(tr, nq);
}

static void aim_loop(void) {
    @autoreleasepool {
        void *domain = p_domain_get();
        if (domain && p_thread_attach) p_thread_attach(domain);
        for (int i = 0; i < 200 && !resolve_aim(); i++) usleep(250000);
        gAimReady = true;
        os_log(OS_LOG_DEFAULT, "[samel] aim %{public}s", gAimReady ? "listo" : "no");
        while (1) {
            if (gAim && [UIApplication sharedApplication].applicationState ==
                        UIApplicationStateActive)
                aim_step();
            usleep(kTickUs);
        }
    }
}

void samel_set_aim(bool on) { gAim = on; }
bool samel_aim_on(void) { return gAim; }
bool samel_ready(void) { return gAimReady; }
void samel_cycle_mode(void) {
    gMode = (gMode == 0) ? 1 : 0;
    [[NSUserDefaults standardUserDefaults] setInteger:gMode forKey:@"samel.mode"];
}
int samel_mode(void) { return gMode; }

// ---------- arranque ----------
static void worker(void) {
    @autoreleasepool {
        for (int i = 0; i < 160 && !resolve_api(); i++) usleep(250000);
        if (!p_domain_get) { os_log(OS_LOG_DEFAULT, "[samel] sin il2cpp"); return; }

        void *domain = NULL;
        for (int i = 0; i < 80 && !domain; i++) { domain = p_domain_get(); if (!domain) usleep(250000); }
        if (!domain) return;
        if (p_thread_attach) p_thread_attach(domain);

        void *img = find_image("Assembly-CSharp");
        if (img) { scan_image(img); scan_aim(img); }

        for (int i = 0; i < 60; i++) {
            if (gColliders == 0) hook_colliders();
            if (gColliders) break;
            usleep(500000);
        }

        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ aim_loop(); });
        os_log(OS_LOG_DEFAULT, "[samel] listo rojo:%d colliders:%d", gHits, gColliders);
    }
}

__attribute__((constructor)) static void init(void) {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (!bid || [bid rangeOfString:@"samel" options:NSCaseInsensitiveSearch].location == NSNotFound)
        return;
    if (gStarted) return;
    gStarted = true;
    gMode = (int)[[NSUserDefaults standardUserDefaults] integerForKey:@"samel.mode"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ samel_overlay_start(); });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ worker(); });
}
