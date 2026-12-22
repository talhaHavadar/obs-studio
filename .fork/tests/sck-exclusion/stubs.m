// Minimal libobs stand-ins so the real mac-capture SCK sources can run outside OBS.
#include <obs-module.h>
#include <util/threading.h>
#include <util/platform.h>
#import <Foundation/Foundation.h>
#include <stdarg.h>
#include <time.h>

struct obs_data { NSMutableDictionary *dict; };
struct obs_data_array { NSMutableArray *items; };

obs_data_t *stub_data_create(void) { obs_data_t *d = calloc(1, sizeof(*d)); d->dict = [[NSMutableDictionary alloc] init]; return d; }
void obs_data_release(obs_data_t *d) { (void) d; }
bool obs_data_get_bool(obs_data_t *d, const char *n) { return [d->dict[@(n)] boolValue]; }
long long obs_data_get_int(obs_data_t *d, const char *n) { return [d->dict[@(n)] longLongValue]; }
const char *obs_data_get_string(obs_data_t *d, const char *n) { id v = d->dict[@(n)]; return [v isKindOfClass:[NSString class]] ? [v UTF8String] : ""; }
void obs_data_set_string(obs_data_t *d, const char *n, const char *v) { d->dict[@(n)] = @(v); }
void obs_data_set_int(obs_data_t *d, const char *n, long long v) { d->dict[@(n)] = @(v); }
void obs_data_set_bool(obs_data_t *d, const char *n, bool v) { d->dict[@(n)] = @(v); }
bool obs_data_has_user_value(obs_data_t *d, const char *n) { return d->dict[@(n)] != nil; }
void obs_data_erase(obs_data_t *d, const char *n) { [d->dict removeObjectForKey:@(n)]; }
obs_data_array_t *obs_data_get_array(obs_data_t *d, const char *n) { NSValue *v = d->dict[@(n)]; return v ? v.pointerValue : NULL; }
void obs_data_set_array(obs_data_t *d, const char *n, obs_data_array_t *a) { d->dict[@(n)] = [NSValue valueWithPointer:a]; }
obs_data_array_t *stub_array_create(void) { obs_data_array_t *a = calloc(1, sizeof(*a)); a->items = [[NSMutableArray alloc] init]; return a; }
void stub_array_push(obs_data_array_t *a, obs_data_t *d) { [a->items addObject:[NSValue valueWithPointer:d]]; }
size_t obs_data_array_count(obs_data_array_t *a) { return a ? a->items.count : 0; }
obs_data_t *obs_data_array_item(obs_data_array_t *a, size_t i) { return [a->items[i] pointerValue]; }
void obs_data_array_release(obs_data_array_t *a) { (void) a; }

void *bmalloc(size_t size) { return malloc(size); }
void bfree(void *p) { free(p); }
void blogva(int level, const char *fmt, va_list args) { fprintf(stderr, "[log %d] ", level); vfprintf(stderr, fmt, args); fprintf(stderr, "\n"); }
void blog(int level, const char *fmt, ...) { va_list a; va_start(a, fmt); blogva(level, fmt, a); va_end(a); }
uint64_t os_gettime_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

bool obs_get_video_info(struct obs_video_info *ovi) { memset(ovi, 0, sizeof(*ovi)); ovi->fps_num = 60; ovi->fps_den = 1; return true; }
void obs_source_update_properties(obs_source_t *s) { (void) s; }
void obs_enter_graphics(void) {}
void obs_leave_graphics(void) {}
int gs_get_device_type(void) { return 2; }
gs_effect_t *obs_get_base_effect(enum obs_base_effect e) { (void) e; return (gs_effect_t *) 1; }
void gs_texture_destroy(gs_texture_t *t) { (void) t; }
const char *obs_module_text(const char *s) { return s; }
void obs_source_output_audio(obs_source_t *s, const struct obs_source_audio *a) { (void) s; (void) a; }
