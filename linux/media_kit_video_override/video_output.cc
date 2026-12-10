// Patched for Kineo:
// 1. Resolves Wayland / X11 EGLDisplay directly via GDK when Flutter 3.38+
//    does not bind an EGLContext on the GTK Platform Thread, restoring full
//    OpenGL ES 3.0 hardware texture rendering (`FlTextureGL`) + VAAPI/NVDEC.
// 2. Releases the isolated mpv EGLContext from the GTK Platform Thread after
//    creation so Flutter's Raster Thread can bind it without `EGL_BAD_ACCESS`.
// 3. Uses atomic new-frame signaling + `MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME=0`
//    so neither Flutter's Raster Thread nor the merged GTK/Dart UI Thread ever
//    blocks waiting for video timestamps.
// 4. Hardens S/W fallback with 64-byte aligned double buffering, 64-bit
//    `size_t` stride, mutex-protected pixel reads, and coalesced idle callbacks.

#include "include/media_kit_video/video_output.h"
#include "include/media_kit_video/texture_gl.h"
#include "include/media_kit_video/texture_sw.h"

#include <epoxy/egl.h>
#include <epoxy/gl.h>
#include <gdk/gdkwayland.h>
#include <gdk/gdkx.h>
#include <stdlib.h>
#include <string.h>

#ifndef EGL_PLATFORM_WAYLAND_KHR
#define EGL_PLATFORM_WAYLAND_KHR 0x31D8
#endif
#ifndef EGL_PLATFORM_X11_KHR
#define EGL_PLATFORM_X11_KHR 0x31D5
#endif
#ifndef EGL_OPENGL_ES3_BIT_KHR
#define EGL_OPENGL_ES3_BIT_KHR 0x00000040
#endif

typedef EGLDisplay (*KineoPfnEglGetPlatformDisplayEXT)(EGLenum platform,
                                                      void* native_display,
                                                      const EGLint* attrib_list);

struct _VideoOutput {
  GObject parent_instance;
  TextureGL* texture_gl;
  EGLDisplay egl_display;
  EGLContext egl_context;
  EGLSurface egl_surface;
  GMutex gl_mutex;

  guint8* sw_front_buffer;
  guint8* sw_back_buffer;
  guint8* sw_copy_buffer;
  guint32 sw_ready_width;
  guint32 sw_ready_height;
  TextureSW* texture_sw;
  GMutex sw_mutex;
  gint sw_idle_pending;

  mpv_handle* handle;
  mpv_render_context* render_context;
  gint64 width;
  gint64 height;
  gint64 cached_mpv_width;
  gint64 cached_mpv_height;
  VideoOutputConfiguration configuration;
  TextureUpdateCallback texture_update_callback;
  gpointer texture_update_callback_context;
  FlTextureRegistrar* texture_registrar;
  gint has_new_frame;
  gint destroyed;
};

G_DEFINE_TYPE(VideoOutput, video_output, G_TYPE_OBJECT)

static guint8* alloc_aligned_sw_buffer() {
  void* ptr = nullptr;
  if (posix_memalign(&ptr, 64, SW_RENDERING_PIXEL_BUFFER_SIZE) != 0 ||
      ptr == nullptr) {
    return (guint8*)g_malloc0(SW_RENDERING_PIXEL_BUFFER_SIZE);
  }
  memset(ptr, 0, SW_RENDERING_PIXEL_BUFFER_SIZE);
  return (guint8*)ptr;
}

static EGLDisplay resolve_platform_egl_display(FlView* view) {
  EGLDisplay current = eglGetCurrentDisplay();
  if (current != EGL_NO_DISPLAY) {
    return current;
  }

  GdkDisplay* gdk_display =
      view != nullptr ? gtk_widget_get_display(GTK_WIDGET(view))
                      : gdk_display_get_default();
  if (gdk_display == nullptr) {
    gdk_display = gdk_display_get_default();
  }
  if (gdk_display == nullptr) {
    return EGL_NO_DISPLAY;
  }

  KineoPfnEglGetPlatformDisplayEXT get_platform_display =
      (KineoPfnEglGetPlatformDisplayEXT)eglGetProcAddress(
          "eglGetPlatformDisplayEXT");

  if (GDK_IS_WAYLAND_DISPLAY(gdk_display)) {
    struct wl_display* wl_dpy = gdk_wayland_display_get_wl_display(gdk_display);
    if (wl_dpy != nullptr) {
      if (get_platform_display != nullptr) {
        EGLDisplay dpy =
            get_platform_display(EGL_PLATFORM_WAYLAND_KHR, wl_dpy, nullptr);
        if (dpy != EGL_NO_DISPLAY) {
          return dpy;
        }
      }
      return eglGetDisplay((EGLNativeDisplayType)wl_dpy);
    }
  } else if (GDK_IS_X11_DISPLAY(gdk_display)) {
    Display* x_dpy = gdk_x11_display_get_xdisplay(gdk_display);
    if (x_dpy != nullptr) {
      if (get_platform_display != nullptr) {
        EGLDisplay dpy =
            get_platform_display(EGL_PLATFORM_X11_KHR, x_dpy, nullptr);
        if (dpy != EGL_NO_DISPLAY) {
          return dpy;
        }
      }
      return eglGetDisplay((EGLNativeDisplayType)x_dpy);
    }
  }

  return eglGetDisplay(EGL_DEFAULT_DISPLAY);
}

static EGLConfig choose_compatible_egl_config(EGLDisplay egl_display,
                                              EGLContext existing_context,
                                              gboolean* out_supports_pbuffer) {
  *out_supports_pbuffer = FALSE;
  EGLConfig config = nullptr;
  EGLint num_configs = 0;

  if (existing_context != EGL_NO_CONTEXT) {
    EGLint config_id = 0;
    if (eglQueryContext(egl_display, existing_context, EGL_CONFIG_ID,
                        &config_id)) {
      EGLint by_id[] = {EGL_CONFIG_ID, config_id, EGL_NONE};
      if (eglChooseConfig(egl_display, by_id, &config, 1, &num_configs) &&
          num_configs > 0 && config != nullptr) {
        EGLint surface_type = 0;
        if (eglGetConfigAttrib(egl_display, config, EGL_SURFACE_TYPE,
                               &surface_type)) {
          *out_supports_pbuffer = (surface_type & EGL_PBUFFER_BIT) != 0;
        }
        return config;
      }
    }
  }

  const EGLint candidates[][13] = {
      {EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE,
       EGL_OPENGL_ES3_BIT_KHR, EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8,
       EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE},
      {EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_RENDERABLE_TYPE,
       EGL_OPENGL_ES3_BIT_KHR, EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8,
       EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE},
      {EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT_KHR, EGL_RED_SIZE, 8,
       EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE,
       EGL_NONE, EGL_NONE},
      {EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_RED_SIZE, 8,
       EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE,
       EGL_NONE, EGL_NONE},
  };

  for (size_t i = 0; i < G_N_ELEMENTS(candidates); i++) {
    num_configs = 0;
    config = nullptr;
    if (eglChooseConfig(egl_display, candidates[i], &config, 1, &num_configs) &&
        num_configs > 0 && config != nullptr) {
      EGLint surface_type = 0;
      if (eglGetConfigAttrib(egl_display, config, EGL_SURFACE_TYPE,
                             &surface_type)) {
        *out_supports_pbuffer = (surface_type & EGL_PBUFFER_BIT) != 0;
      }
      return config;
    }
  }

  return nullptr;
}

static void query_mpv_video_out_dimensions(VideoOutput* self,
                                           gint64* out_w,
                                           gint64* out_h) {
  *out_w = 0;
  *out_h = 0;
  if (self->handle == nullptr) {
    return;
  }
  mpv_node params;
  if (mpv_get_property(self->handle, "video-out-params", MPV_FORMAT_NODE,
                       &params) < 0) {
    return;
  }
  int64_t dw = 0, dh = 0, rotate = 0;
  if (params.format == MPV_FORMAT_NODE_MAP) {
    for (int32_t i = 0; i < params.u.list->num; i++) {
      char* key = params.u.list->keys[i];
      auto value = params.u.list->values[i];
      if (value.format == MPV_FORMAT_INT64) {
        if (strcmp(key, "dw") == 0) {
          dw = value.u.int64;
        } else if (strcmp(key, "dh") == 0) {
          dh = value.u.int64;
        } else if (strcmp(key, "rotate") == 0) {
          rotate = value.u.int64;
        }
      }
    }
    mpv_free_node_contents(&params);
  }
  *out_w = (rotate == 0 || rotate == 180) ? dw : dh;
  *out_h = (rotate == 0 || rotate == 180) ? dh : dw;
}

static void clamp_sw_dimensions(gint64* inout_w, gint64* inout_h) {
  gint64 w = *inout_w;
  gint64 h = *inout_h;
  if (w <= 0 || h <= 0) {
    return;
  }
  if (w > SW_RENDERING_MAX_WIDTH) {
    h = (h * SW_RENDERING_MAX_WIDTH) / w;
    w = SW_RENDERING_MAX_WIDTH;
  }
  if (h > SW_RENDERING_MAX_HEIGHT) {
    w = (w * SW_RENDERING_MAX_HEIGHT) / h;
    h = SW_RENDERING_MAX_HEIGHT;
  }
  if (w < 1) w = 1;
  if (h < 1) h = 1;
  *inout_w = w;
  *inout_h = h;
}

static void video_output_dispose(GObject* object) {
  VideoOutput* self = VIDEO_OUTPUT(object);
  g_atomic_int_set(&self->destroyed, 1);

  if (self->render_context != nullptr) {
    mpv_render_context_set_update_callback(self->render_context, nullptr,
                                           nullptr);
  }

  // H/W cleanup
  if (self->texture_gl != nullptr) {
    fl_texture_registrar_unregister_texture(self->texture_registrar,
                                            FL_TEXTURE(self->texture_gl));

    g_mutex_lock(&self->gl_mutex);

    EGLDisplay prev_display = eglGetCurrentDisplay();
    EGLContext prev_context = eglGetCurrentContext();
    EGLSurface prev_draw = eglGetCurrentSurface(EGL_DRAW);
    EGLSurface prev_read = eglGetCurrentSurface(EGL_READ);

    if (self->egl_display != EGL_NO_DISPLAY &&
        self->egl_context != EGL_NO_CONTEXT) {
      eglMakeCurrent(self->egl_display, self->egl_surface, self->egl_surface,
                     self->egl_context);
    }

    texture_gl_cleanup_mpv_resources(self->texture_gl);

    if (self->render_context != nullptr) {
      mpv_render_context_free(self->render_context);
      self->render_context = nullptr;
    }

    if (prev_context != EGL_NO_CONTEXT && prev_display != EGL_NO_DISPLAY) {
      eglMakeCurrent(prev_display, prev_draw, prev_read, prev_context);
    } else if (self->egl_display != EGL_NO_DISPLAY) {
      eglMakeCurrent(self->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                     EGL_NO_CONTEXT);
    }

    if (self->egl_context != EGL_NO_CONTEXT) {
      eglDestroyContext(self->egl_display, self->egl_context);
      self->egl_context = EGL_NO_CONTEXT;
    }
    if (self->egl_surface != EGL_NO_SURFACE) {
      eglDestroySurface(self->egl_display, self->egl_surface);
      self->egl_surface = EGL_NO_SURFACE;
    }

    g_mutex_unlock(&self->gl_mutex);

    g_object_unref(self->texture_gl);
    self->texture_gl = nullptr;
  }

  // S/W cleanup
  if (self->texture_sw != nullptr) {
    fl_texture_registrar_unregister_texture(self->texture_registrar,
                                            FL_TEXTURE(self->texture_sw));
    g_mutex_lock(&self->sw_mutex);
    if (self->render_context != nullptr) {
      mpv_render_context_free(self->render_context);
      self->render_context = nullptr;
    }
    free(self->sw_front_buffer);
    free(self->sw_back_buffer);
    free(self->sw_copy_buffer);
    self->sw_front_buffer = nullptr;
    self->sw_back_buffer = nullptr;
    self->sw_copy_buffer = nullptr;
    g_mutex_unlock(&self->sw_mutex);

    g_object_unref(self->texture_sw);
    self->texture_sw = nullptr;
  }

  g_mutex_clear(&self->gl_mutex);
  g_mutex_clear(&self->sw_mutex);
  G_OBJECT_CLASS(video_output_parent_class)->dispose(object);
}

static void video_output_class_init(VideoOutputClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = video_output_dispose;
}

static void video_output_init(VideoOutput* self) {
  self->texture_gl = nullptr;
  self->egl_display = EGL_NO_DISPLAY;
  self->egl_context = EGL_NO_CONTEXT;
  self->egl_surface = EGL_NO_SURFACE;
  self->sw_front_buffer = nullptr;
  self->sw_back_buffer = nullptr;
  self->sw_copy_buffer = nullptr;
  self->sw_ready_width = 0;
  self->sw_ready_height = 0;
  self->texture_sw = nullptr;
  self->sw_idle_pending = 0;
  self->handle = nullptr;
  self->render_context = nullptr;
  self->width = 0;
  self->height = 0;
  self->cached_mpv_width = 0;
  self->cached_mpv_height = 0;
  self->configuration = VideoOutputConfiguration{};
  self->texture_update_callback = nullptr;
  self->texture_update_callback_context = nullptr;
  self->texture_registrar = nullptr;
  self->has_new_frame = 0;
  self->destroyed = 0;
  g_mutex_init(&self->gl_mutex);
  g_mutex_init(&self->sw_mutex);
}

VideoOutput* video_output_new(FlTextureRegistrar* texture_registrar,
                              FlView* view,
                              gint64 handle,
                              VideoOutputConfiguration configuration) {
  VideoOutput* self = VIDEO_OUTPUT(g_object_new(video_output_get_type(), nullptr));
  self->texture_registrar = texture_registrar;
  self->handle = (mpv_handle*)handle;
  self->width = configuration.width;
  self->height = configuration.height;
  self->configuration = configuration;

#ifndef MPV_RENDER_API_TYPE_SW
  if (!self->configuration.enable_hardware_acceleration) {
    g_printerr("media_kit: VideoOutput: S/W rendering is not supported.\n");
  }
  self->configuration.enable_hardware_acceleration = true;
#endif

  mpv_set_option_string(self->handle, "video-sync", "audio");
  // Small 10ms timing offset prevents PulseAudio/PipeWire late-frame drops
  // while keeping non-blocking FBO rendering tightly synced to audio.
  mpv_set_option_string(self->handle, "video-timing-offset", "0.010");

  gboolean hardware_acceleration_supported = FALSE;

  if (self->configuration.enable_hardware_acceleration) {
    EGLDisplay prev_display = eglGetCurrentDisplay();
    EGLContext prev_context = eglGetCurrentContext();
    EGLSurface prev_draw = eglGetCurrentSurface(EGL_DRAW);
    EGLSurface prev_read = eglGetCurrentSurface(EGL_READ);

    EGLDisplay target_display = resolve_platform_egl_display(view);
    if (target_display != EGL_NO_DISPLAY &&
        eglInitialize(target_display, nullptr, nullptr)) {
      self->egl_display = target_display;
      eglBindAPI(EGL_OPENGL_ES_API);

      gboolean supports_pbuffer = FALSE;
      EGLConfig config = choose_compatible_egl_config(
          self->egl_display, prev_context, &supports_pbuffer);

      if (config != nullptr) {
        const EGLint es3_attribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
        const EGLint es2_attribs[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};

        self->egl_context = eglCreateContext(self->egl_display, config,
                                             EGL_NO_CONTEXT, es3_attribs);
        if (self->egl_context == EGL_NO_CONTEXT) {
          self->egl_context = eglCreateContext(self->egl_display, config,
                                               EGL_NO_CONTEXT, es2_attribs);
        }

        if (self->egl_context != EGL_NO_CONTEXT) {
          gboolean made_current = eglMakeCurrent(
              self->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
              self->egl_context);
          if (!made_current && supports_pbuffer) {
            const EGLint pb_attribs[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
            self->egl_surface = eglCreatePbufferSurface(
                self->egl_display, config, pb_attribs);
            if (self->egl_surface != EGL_NO_SURFACE) {
              made_current = eglMakeCurrent(self->egl_display,
                                            self->egl_surface,
                                            self->egl_surface,
                                            self->egl_context);
            }
          }

          if (made_current) {
            self->texture_gl = texture_gl_new(self);
            if (fl_texture_registrar_register_texture(
                    texture_registrar, FL_TEXTURE(self->texture_gl))) {
              mpv_opengl_init_params gl_init_params{
                  [](void*, const char* name) -> void* {
                    return (void*)eglGetProcAddress(name);
                  },
                  nullptr,
              };

              mpv_render_param params[] = {
                  {MPV_RENDER_PARAM_API_TYPE,
                   (void*)MPV_RENDER_API_TYPE_OPENGL},
                  {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS,
                   (void*)&gl_init_params},
                  {MPV_RENDER_PARAM_INVALID, nullptr},
                  {MPV_RENDER_PARAM_INVALID, nullptr},
              };

              GdkDisplay* gdk_dpy =
                  view != nullptr ? gtk_widget_get_display(GTK_WIDGET(view))
                                  : gdk_display_get_default();
              if (gdk_dpy != nullptr) {
                if (GDK_IS_WAYLAND_DISPLAY(gdk_dpy)) {
                  params[2].type = MPV_RENDER_PARAM_WL_DISPLAY;
                  params[2].data = gdk_wayland_display_get_wl_display(gdk_dpy);
                } else if (GDK_IS_X11_DISPLAY(gdk_dpy)) {
                  params[2].type = MPV_RENDER_PARAM_X11_DISPLAY;
                  params[2].data = gdk_x11_display_get_xdisplay(gdk_dpy);
                }
              }

              if (mpv_render_context_create(&self->render_context, self->handle,
                                            params) == 0) {
                mpv_render_context_set_update_callback(
                    self->render_context,
                    [](void* data) {
                      VideoOutput* vo = (VideoOutput*)data;
                      if (g_atomic_int_get(&vo->destroyed)) {
                        return;
                      }
                      g_atomic_int_set(&vo->has_new_frame, 1);
                      fl_texture_registrar_mark_texture_frame_available(
                          vo->texture_registrar, FL_TEXTURE(vo->texture_gl));
                    },
                    self);
                hardware_acceleration_supported = TRUE;
                g_print(
                    "media_kit: VideoOutput: H/W OpenGL ES rendering active "
                    "(non-blocking isolated EGL context).\n");
              } else {
                fl_texture_registrar_unregister_texture(
                    texture_registrar, FL_TEXTURE(self->texture_gl));
                g_object_unref(self->texture_gl);
                self->texture_gl = nullptr;
              }
            } else {
              g_object_unref(self->texture_gl);
              self->texture_gl = nullptr;
            }

            // Always unbind `self->egl_context` from the Platform Thread so
            // Flutter's Raster Thread can bind it freely without EGL_BAD_ACCESS.
            if (prev_context != EGL_NO_CONTEXT &&
                prev_display != EGL_NO_DISPLAY) {
              eglMakeCurrent(prev_display, prev_draw, prev_read, prev_context);
            } else {
              eglMakeCurrent(self->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                             EGL_NO_CONTEXT);
            }
          }

          if (!hardware_acceleration_supported) {
            if (self->egl_context != EGL_NO_CONTEXT) {
              eglDestroyContext(self->egl_display, self->egl_context);
              self->egl_context = EGL_NO_CONTEXT;
            }
            if (self->egl_surface != EGL_NO_SURFACE) {
              eglDestroySurface(self->egl_display, self->egl_surface);
              self->egl_surface = EGL_NO_SURFACE;
            }
          }
        }
      }
    }
  }

#ifdef MPV_RENDER_API_TYPE_SW
  if (!hardware_acceleration_supported) {
    g_printerr("media_kit: VideoOutput: Falling back to aligned S/W rendering.\n");
    self->sw_front_buffer = alloc_aligned_sw_buffer();
    self->sw_back_buffer = alloc_aligned_sw_buffer();
    self->sw_copy_buffer = alloc_aligned_sw_buffer();
    self->texture_gl = nullptr;
    self->texture_sw = texture_sw_new(self);
    if (fl_texture_registrar_register_texture(texture_registrar,
                                              FL_TEXTURE(self->texture_sw))) {
      mpv_render_param params[] = {
          {MPV_RENDER_PARAM_API_TYPE, (void*)MPV_RENDER_API_TYPE_SW},
          {MPV_RENDER_PARAM_INVALID, nullptr},
      };
      if (mpv_render_context_create(&self->render_context, self->handle,
                                    params) == 0) {
        mpv_render_context_set_update_callback(
            self->render_context,
            [](void* data) {
              VideoOutput* vo = (VideoOutput*)data;
              if (g_atomic_int_get(&vo->destroyed)) {
                return;
              }
              if (!g_atomic_int_compare_and_exchange(&vo->sw_idle_pending, 0,
                                                     1)) {
                return;
              }
              gdk_threads_add_idle(
                  [](gpointer user_data) -> gboolean {
                    VideoOutput* vo = (VideoOutput*)user_data;
                    g_atomic_int_set(&vo->sw_idle_pending, 0);
                    if (g_atomic_int_get(&vo->destroyed)) {
                      return FALSE;
                    }
                    gint64 width = video_output_get_width(vo);
                    gint64 height = video_output_get_height(vo);
                    if (width <= 0 || height <= 0) {
                      return FALSE;
                    }
                    clamp_sw_dimensions(&width, &height);

                    g_mutex_lock(&vo->sw_mutex);
                    if (vo->render_context != nullptr &&
                        vo->sw_back_buffer != nullptr) {
                      mpv_render_context_update(vo->render_context);
                      int size[2] = {(int)width, (int)height};
                      size_t stride = (size_t)width * 4;
                      int block_for_target_time = 0;
                      mpv_render_param render_params[] = {
                          {MPV_RENDER_PARAM_SW_SIZE, size},
                          {MPV_RENDER_PARAM_SW_FORMAT, (void*)"rgb0"},
                          {MPV_RENDER_PARAM_SW_STRIDE, &stride},
                          {MPV_RENDER_PARAM_SW_POINTER, vo->sw_back_buffer},
                          {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME,
                           &block_for_target_time},
                          {MPV_RENDER_PARAM_INVALID, nullptr},
                      };
                      mpv_render_context_render(vo->render_context,
                                                render_params);
                      guint8* tmp = vo->sw_front_buffer;
                      vo->sw_front_buffer = vo->sw_back_buffer;
                      vo->sw_back_buffer = tmp;
                      vo->sw_ready_width = (guint32)width;
                      vo->sw_ready_height = (guint32)height;
                      fl_texture_registrar_mark_texture_frame_available(
                          vo->texture_registrar, FL_TEXTURE(vo->texture_sw));
                    }
                    g_mutex_unlock(&vo->sw_mutex);
                    return FALSE;
                  },
                  data);
            },
            self);
      }
    }
  }
#endif

  return self;
}

void video_output_set_texture_update_callback(
    VideoOutput* self,
    TextureUpdateCallback texture_update_callback,
    gpointer texture_update_callback_context) {
  self->texture_update_callback = texture_update_callback;
  self->texture_update_callback_context = texture_update_callback_context;
  gint64 texture_id = video_output_get_texture_id(self);
  if (self->width == 0 || self->height == 0) {
    self->texture_update_callback(texture_id, 1, 1,
                                  self->texture_update_callback_context);
  } else {
    self->texture_update_callback(texture_id, self->width, self->height,
                                  self->texture_update_callback_context);
  }
}

void video_output_set_size(VideoOutput* self, gint64 width, gint64 height) {
  if (self->texture_gl != nullptr) {
    self->width = width;
    self->height = height;
    if (width > 0 && height > 0) {
      self->cached_mpv_width = width;
      self->cached_mpv_height = height;
      g_atomic_int_set(&self->has_new_frame, 1);
      fl_texture_registrar_mark_texture_frame_available(
          self->texture_registrar, FL_TEXTURE(self->texture_gl));
    }
  }
  if (self->texture_sw != nullptr) {
    gint64 w = width;
    gint64 h = height;
    if (w > 0 && h > 0) {
      clamp_sw_dimensions(&w, &h);
    } else {
      w = 0;
      h = 0;
    }
    self->width = w;
    self->height = h;
  }
}

mpv_render_context* video_output_get_render_context(VideoOutput* self) {
  return self->render_context;
}

EGLDisplay video_output_get_egl_display(VideoOutput* self) {
  return self->egl_display;
}

EGLContext video_output_get_egl_context(VideoOutput* self) {
  return self->egl_context;
}

EGLSurface video_output_get_egl_surface(VideoOutput* self) {
  return self->egl_surface;
}

guint8* video_output_get_pixel_buffer(VideoOutput* self) {
  return self->sw_front_buffer;
}

gboolean video_output_copy_sw_buffer(VideoOutput* self,
                                     const guint8** out_buffer,
                                     guint32* out_width,
                                     guint32* out_height) {
  g_mutex_lock(&self->sw_mutex);
  if (self->sw_front_buffer == nullptr || self->sw_copy_buffer == nullptr ||
      self->sw_ready_width == 0 || self->sw_ready_height == 0) {
    g_mutex_unlock(&self->sw_mutex);
    return FALSE;
  }
  guint32 w = self->sw_ready_width;
  guint32 h = self->sw_ready_height;
  size_t bytes = (size_t)w * (size_t)h * 4;
  if (bytes <= SW_RENDERING_PIXEL_BUFFER_SIZE) {
    memcpy(self->sw_copy_buffer, self->sw_front_buffer, bytes);
  }
  *out_buffer = self->sw_copy_buffer;
  *out_width = w;
  *out_height = h;
  g_mutex_unlock(&self->sw_mutex);
  return TRUE;
}

gboolean video_output_is_destroyed(VideoOutput* self) {
  return g_atomic_int_get(&self->destroyed) != 0;
}

gboolean video_output_consume_new_frame(VideoOutput* self) {
  return g_atomic_int_compare_and_exchange(&self->has_new_frame, 1, 0);
}

void video_output_lock_gl(VideoOutput* self) {
  g_mutex_lock(&self->gl_mutex);
}

void video_output_unlock_gl(VideoOutput* self) {
  g_mutex_unlock(&self->gl_mutex);
}

gint64 video_output_get_width(VideoOutput* self) {
  if (self->width > 0) {
    return self->width;
  }
  if (self->cached_mpv_width > 0) {
    return self->cached_mpv_width;
  }
  gint64 w = 0, h = 0;
  query_mpv_video_out_dimensions(self, &w, &h);
  if (self->texture_sw != nullptr && w > 0 && h > 0) {
    clamp_sw_dimensions(&w, &h);
  }
  if (w > 0 && h > 0) {
    self->cached_mpv_width = w;
    self->cached_mpv_height = h;
  }
  return w;
}

gint64 video_output_get_height(VideoOutput* self) {
  if (self->width > 0 && self->height > 0) {
    return self->height;
  }
  if (self->cached_mpv_height > 0) {
    return self->cached_mpv_height;
  }
  gint64 w = 0, h = 0;
  query_mpv_video_out_dimensions(self, &w, &h);
  if (self->texture_sw != nullptr && w > 0 && h > 0) {
    clamp_sw_dimensions(&w, &h);
  }
  if (w > 0 && h > 0) {
    self->cached_mpv_width = w;
    self->cached_mpv_height = h;
  }
  return h;
}

gint64 video_output_get_texture_id(VideoOutput* self) {
  if (self->texture_gl != nullptr) {
    return (gint64)self->texture_gl;
  }
  if (self->texture_sw != nullptr) {
    return (gint64)self->texture_sw;
  }
  g_assert_not_reached();
  return -1;
}

void video_output_notify_texture_update(VideoOutput* self) {
  gint64 id = video_output_get_texture_id(self);
  gint64 width = video_output_get_width(self);
  gint64 height = video_output_get_height(self);
  gpointer context = self->texture_update_callback_context;
  if (self->texture_update_callback != nullptr && width > 0 && height > 0) {
    self->texture_update_callback(id, width, height, context);
  }
}
