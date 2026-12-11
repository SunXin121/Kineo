// Patched for Kineo:
// - Non-blocking `MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME = 0` rendering so
//   Flutter's Raster Thread never stalls on 24/30/60fps video timestamps.
// - Fast-path skip when Flutter repaints UI/Danmaku at 60/120/144Hz between
//   video frames (zero EGL context switch, zero redundant 4K render).
// - Sized `GL_RGBA8` FBO & texture format required by Flutter Linux & NVIDIA
//   EGLImage, plus GPU-side `EGLSyncKHR` fence synchronization and Flutter
//   `GL_TEXTURE_BINDING_2D` preservation.

#include "include/media_kit_video/texture_gl.h"

#include <epoxy/egl.h>
#include <epoxy/gl.h>

#ifndef GL_RGBA8
#define GL_RGBA8 0x8058
#endif
#ifndef EGL_GL_TEXTURE_2D_KHR
#define EGL_GL_TEXTURE_2D_KHR 0x30B1
#endif
#ifndef EGL_SYNC_FENCE_KHR
#define EGL_SYNC_FENCE_KHR 0x30F9
#endif
#ifndef EGL_NO_SYNC_KHR
#define EGL_NO_SYNC_KHR ((EGLSyncKHR)0)
#endif

typedef EGLImageKHR (*KineoPfnEglCreateImageKHR)(EGLDisplay dpy,
                                                EGLContext ctx,
                                                EGLenum target,
                                                EGLClientBuffer buffer,
                                                const EGLint* attrib_list);
typedef EGLBoolean (*KineoPfnEglDestroyImageKHR)(EGLDisplay dpy,
                                                EGLImageKHR image);
typedef void (*KineoPfnGlEGLImageTargetTexture2DOES)(GLenum target,
                                                    GLeglImageOES image);
typedef EGLSyncKHR (*KineoPfnEglCreateSyncKHR)(EGLDisplay dpy,
                                              EGLenum type,
                                              const EGLint* attrib_list);
typedef EGLBoolean (*KineoPfnEglDestroySyncKHR)(EGLDisplay dpy, EGLSyncKHR sync);
typedef EGLint (*KineoPfnEglWaitSyncKHR)(EGLDisplay dpy,
                                        EGLSyncKHR sync,
                                        EGLint flags);

static KineoPfnEglCreateImageKHR pfn_eglCreateImageKHR = nullptr;
static KineoPfnEglDestroyImageKHR pfn_eglDestroyImageKHR = nullptr;
static KineoPfnGlEGLImageTargetTexture2DOES pfn_glEGLImageTargetTexture2DOES =
    nullptr;
static KineoPfnEglCreateSyncKHR pfn_eglCreateSyncKHR = nullptr;
static KineoPfnEglDestroySyncKHR pfn_eglDestroySyncKHR = nullptr;
static KineoPfnEglWaitSyncKHR pfn_eglWaitSyncKHR = nullptr;

static void init_egl_extensions_once() {
  static gsize initialized = 0;
  if (g_once_init_enter(&initialized)) {
    pfn_eglCreateImageKHR =
        (KineoPfnEglCreateImageKHR)eglGetProcAddress("eglCreateImageKHR");
    pfn_eglDestroyImageKHR =
        (KineoPfnEglDestroyImageKHR)eglGetProcAddress("eglDestroyImageKHR");
    pfn_glEGLImageTargetTexture2DOES =
        (KineoPfnGlEGLImageTargetTexture2DOES)eglGetProcAddress(
            "glEGLImageTargetTexture2DOES");
    pfn_eglCreateSyncKHR =
        (KineoPfnEglCreateSyncKHR)eglGetProcAddress("eglCreateSyncKHR");
    pfn_eglDestroySyncKHR =
        (KineoPfnEglDestroySyncKHR)eglGetProcAddress("eglDestroySyncKHR");
    pfn_eglWaitSyncKHR =
        (KineoPfnEglWaitSyncKHR)eglGetProcAddress("eglWaitSyncKHR");
    g_once_init_leave(&initialized, 1);
  }
}

struct _TextureGL {
  FlTextureGL parent_instance;
  guint32 name;
  guint32 dummy_name;
  guint32 fbo;
  guint32 mpv_texture;
  EGLImageKHR egl_image;
  EGLContext flutter_context;
  guint32 current_width;
  guint32 current_height;
  VideoOutput* video_output;
};

typedef struct {
  EGLContext context;
  guint32 texture_id;
} RetiredFlutterTexture;

static GMutex g_retired_mutex;
static GArray* g_retired_textures = nullptr;
static gint g_retired_count = 0;

static void retire_flutter_texture(EGLContext ctx, guint32 tex_id) {
  if (ctx == EGL_NO_CONTEXT || tex_id == 0) {
    return;
  }
  g_mutex_lock(&g_retired_mutex);
  if (g_retired_textures == nullptr) {
    g_retired_textures =
        g_array_new(FALSE, FALSE, sizeof(RetiredFlutterTexture));
  }
  RetiredFlutterTexture entry{ctx, tex_id};
  g_array_append_val(g_retired_textures, entry);
  g_atomic_int_set(&g_retired_count, (gint)g_retired_textures->len);
  g_mutex_unlock(&g_retired_mutex);
}

static void drain_retired_flutter_textures(EGLContext current_ctx) {
  if (current_ctx == EGL_NO_CONTEXT ||
      g_atomic_int_get(&g_retired_count) == 0) {
    return;
  }
  g_mutex_lock(&g_retired_mutex);
  if (g_retired_textures != nullptr && g_retired_textures->len > 0) {
    guint i = 0;
    while (i < g_retired_textures->len) {
      RetiredFlutterTexture entry =
          g_array_index(g_retired_textures, RetiredFlutterTexture, i);
      if (entry.context == current_ctx) {
        if (entry.texture_id != 0) {
          glDeleteTextures(1, &entry.texture_id);
        }
        g_array_remove_index_fast(g_retired_textures, i);
      } else {
        i++;
      }
    }
    g_atomic_int_set(&g_retired_count, (gint)g_retired_textures->len);
  }
  g_mutex_unlock(&g_retired_mutex);
}

G_DEFINE_TYPE(TextureGL, texture_gl, fl_texture_gl_get_type())

static void texture_gl_init(TextureGL* self) {
  self->name = 0;
  self->dummy_name = 0;
  self->fbo = 0;
  self->mpv_texture = 0;
  self->egl_image = EGL_NO_IMAGE_KHR;
  self->flutter_context = EGL_NO_CONTEXT;
  self->current_width = 1;
  self->current_height = 1;
  self->video_output = nullptr;
}

void texture_gl_cleanup_mpv_resources(TextureGL* self) {
  if (self == nullptr) {
    return;
  }
  VideoOutput* vo = self->video_output;
  if (self->egl_image != EGL_NO_IMAGE_KHR && vo != nullptr &&
      pfn_eglDestroyImageKHR != nullptr) {
    EGLDisplay dpy = video_output_get_egl_display(vo);
    if (dpy != EGL_NO_DISPLAY) {
      pfn_eglDestroyImageKHR(dpy, self->egl_image);
    }
    self->egl_image = EGL_NO_IMAGE_KHR;
  }
  if (self->mpv_texture != 0) {
    glDeleteTextures(1, &self->mpv_texture);
    self->mpv_texture = 0;
  }
  if (self->fbo != 0) {
    glDeleteFramebuffers(1, &self->fbo);
    self->fbo = 0;
  }
}

static void texture_gl_dispose(GObject* object) {
  TextureGL* self = TEXTURE_GL(object);
  EGLContext current_ctx = eglGetCurrentContext();
  if (self->flutter_context != EGL_NO_CONTEXT &&
      current_ctx == self->flutter_context) {
    if (self->name != 0) {
      glDeleteTextures(1, &self->name);
      self->name = 0;
    }
    if (self->dummy_name != 0) {
      glDeleteTextures(1, &self->dummy_name);
      self->dummy_name = 0;
    }
  } else {
    // Disposed on GTK Platform Thread while `flutter_context` belongs to
    // Flutter's Raster Thread: queue texture IDs for Raster-Thread reclamation
    // so 33.2 MB 4K EGLImage sibling storage is never leaked nor deleted in the
    // wrong EGLContext.
    retire_flutter_texture(self->flutter_context, self->name);
    retire_flutter_texture(self->flutter_context, self->dummy_name);
    self->name = 0;
    self->dummy_name = 0;
  }
  self->flutter_context = EGL_NO_CONTEXT;
  self->current_width = 1;
  self->current_height = 1;
  self->video_output = nullptr;
  G_OBJECT_CLASS(texture_gl_parent_class)->dispose(object);
}

static void texture_gl_class_init(TextureGLClass* klass) {
  FL_TEXTURE_GL_CLASS(klass)->populate = texture_gl_populate_texture;
  G_OBJECT_CLASS(klass)->dispose = texture_gl_dispose;
}

TextureGL* texture_gl_new(VideoOutput* video_output) {
  init_egl_extensions_once();
  TextureGL* self = TEXTURE_GL(g_object_new(texture_gl_get_type(), nullptr));
  self->video_output = video_output;
  return self;
}

static void ensure_dummy_texture(TextureGL* self) {
  if (self->dummy_name != 0) {
    return;
  }
  EGLContext cur_ctx = eglGetCurrentContext();
  if (cur_ctx != EGL_NO_CONTEXT) {
    self->flutter_context = cur_ctx;
  }
  GLint prev_tex = 0;
  glGetIntegerv(GL_TEXTURE_BINDING_2D, &prev_tex);
  glGenTextures(1, &self->dummy_name);
  glBindTexture(GL_TEXTURE_2D, self->dummy_name);
  const guint8 black_pixel[4] = {0, 0, 0, 255};
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE,
               black_pixel);
  glBindTexture(GL_TEXTURE_2D, (GLuint)prev_tex);
}

gboolean texture_gl_populate_texture(FlTextureGL* texture,
                                     guint32* target,
                                     guint32* name,
                                     guint32* width,
                                     guint32* height,
                                     GError** error) {
  (void)error;
  TextureGL* self = TEXTURE_GL(texture);
  VideoOutput* video_output = self->video_output;
  EGLContext flutter_context = eglGetCurrentContext();
  drain_retired_flutter_textures(flutter_context);

  if (video_output == nullptr || video_output_is_destroyed(video_output)) {
    ensure_dummy_texture(self);
    *target = GL_TEXTURE_2D;
    *name = self->name != 0 ? self->name : self->dummy_name;
    *width = self->name != 0 ? self->current_width : 1;
    *height = self->name != 0 ? self->current_height : 1;
    return TRUE;
  }

  video_output_lock_gl(video_output);

  if (video_output_is_destroyed(video_output) ||
      video_output_get_render_context(video_output) == nullptr) {
    video_output_unlock_gl(video_output);
    ensure_dummy_texture(self);
    *target = GL_TEXTURE_2D;
    *name = self->name != 0 ? self->name : self->dummy_name;
    *width = self->name != 0 ? self->current_width : 1;
    *height = self->name != 0 ? self->current_height : 1;
    return TRUE;
  }

  gboolean has_new_frame = video_output_consume_new_frame(video_output);
  gboolean first_frame =
      (self->name == 0 || self->fbo == 0 || self->mpv_texture == 0);

  // Fast path: 60-144Hz UI / Danmaku repaint when neither mpv nor `set_size`
  // produced a new frame. Zero mpv property IPC, zero EGL context switches,
  // zero redundant 4K FBO renders, and 100% race-free against `dispose`.
  if (!first_frame && !has_new_frame) {
    *target = GL_TEXTURE_2D;
    *name = self->name;
    *width = self->current_width;
    *height = self->current_height;
    video_output_unlock_gl(video_output);
    return TRUE;
  }

  gint64 raw_w = 0;
  gint64 raw_h = 0;
  video_output_get_dimensions(video_output, &raw_w, &raw_h, TRUE);

  gboolean notify_resize = FALSE;

  if (pfn_eglCreateImageKHR != nullptr &&
      pfn_glEGLImageTargetTexture2DOES != nullptr) {
    guint32 required_width = raw_w > 0 ? (guint32)raw_w : 0;
    guint32 required_height = raw_h > 0 ? (guint32)raw_h : 0;
    gboolean resize =
        (required_width > 0 && required_height > 0) &&
        (self->current_width != required_width ||
         self->current_height != required_height);

    if (!first_frame && !resize && !has_new_frame) {
      *target = GL_TEXTURE_2D;
      *name = self->name;
      *width = self->current_width;
      *height = self->current_height;
      video_output_unlock_gl(video_output);
      return TRUE;
    }

    EGLDisplay flutter_display = eglGetCurrentDisplay();
    EGLSurface flutter_draw = eglGetCurrentSurface(EGL_DRAW);
    EGLSurface flutter_read = eglGetCurrentSurface(EGL_READ);

    EGLDisplay egl_display = video_output_get_egl_display(video_output);
    EGLContext egl_context = video_output_get_egl_context(video_output);
    EGLSurface egl_surface = video_output_get_egl_surface(video_output);
    mpv_render_context* render_context =
        video_output_get_render_context(video_output);

    // Single `Flutter -> mpv -> Flutter` context switch pair (even on
    // first_frame / resize, cutting EGL context switches and flushes in half).
    if (eglMakeCurrent(egl_display, egl_surface, egl_surface, egl_context)) {
      uint64_t flags = mpv_render_context_update(render_context);
      gboolean mpv_has_frame = (flags & MPV_RENDER_UPDATE_FRAME) != 0;

      // If `video-out-params` became valid inside `mpv_render_context_update`,
      // refresh dimensions before allocating the FBO.
      if ((required_width == 0 || required_height == 0) && mpv_has_frame) {
        video_output_get_dimensions(video_output, &raw_w, &raw_h, TRUE);
        if (raw_w > 0 && raw_h > 0) {
          required_width = (guint32)raw_w;
          required_height = (guint32)raw_h;
          resize = (self->current_width != required_width ||
                    self->current_height != required_height);
        }
      }

      gboolean rebind_flutter_target = FALSE;
      if ((first_frame || resize) && required_width > 0 &&
          required_height > 0) {
        if (!first_frame) {
          texture_gl_cleanup_mpv_resources(self);
        }

        glGenFramebuffers(1, &self->fbo);
        glBindFramebuffer(GL_FRAMEBUFFER, self->fbo);

        glGenTextures(1, &self->mpv_texture);
        glBindTexture(GL_TEXTURE_2D, self->mpv_texture);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, (GLsizei)required_width,
                     (GLsizei)required_height, 0, GL_RGBA, GL_UNSIGNED_BYTE,
                     nullptr);

        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                               GL_TEXTURE_2D, self->mpv_texture, 0);
        GLenum fb_status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
        glBindTexture(GL_TEXTURE_2D, 0);

        if (fb_status == GL_FRAMEBUFFER_COMPLETE) {
          const EGLint egl_image_attribs[] = {EGL_NONE};
          self->egl_image = pfn_eglCreateImageKHR(
              egl_display, egl_context, EGL_GL_TEXTURE_2D_KHR,
              (EGLClientBuffer)(guintptr)self->mpv_texture, egl_image_attribs);
        }

        if (self->egl_image != EGL_NO_IMAGE_KHR) {
          self->current_width = required_width;
          self->current_height = required_height;
          rebind_flutter_target = TRUE;
        } else {
          glBindFramebuffer(GL_FRAMEBUFFER, 0);
          texture_gl_cleanup_mpv_resources(self);
        }
      }

      EGLSyncKHR fence = EGL_NO_SYNC_KHR;
      // Only invoke 4K `mpv_render_context_render` when an actual frame update
      // or FBO allocation/resize occurred — never on non-frame mpv notifications!
      if (self->fbo != 0 && self->egl_image != EGL_NO_IMAGE_KHR &&
          (rebind_flutter_target || mpv_has_frame)) {
        glBindFramebuffer(GL_FRAMEBUFFER, self->fbo);
        glViewport(0, 0, (GLsizei)self->current_width,
                   (GLsizei)self->current_height);

        mpv_opengl_fbo fbo{(gint32)self->fbo, (gint32)self->current_width,
                           (gint32)self->current_height, GL_RGBA8};
        int flip_y = 0;
        int block_for_target_time = 0;
        mpv_render_param params[] = {
            {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
            {MPV_RENDER_PARAM_FLIP_Y, &flip_y},
            {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block_for_target_time},
            {MPV_RENDER_PARAM_INVALID, nullptr},
        };
        mpv_render_context_render(render_context, params);
        glBindFramebuffer(GL_FRAMEBUFFER, 0);

        if (pfn_eglCreateSyncKHR != nullptr && pfn_eglWaitSyncKHR != nullptr &&
            pfn_eglDestroySyncKHR != nullptr &&
            flutter_display == egl_display) {
          fence =
              pfn_eglCreateSyncKHR(egl_display, EGL_SYNC_FENCE_KHR, nullptr);
        }
        glFlush();
      } else {
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
      }

      eglMakeCurrent(flutter_display, flutter_draw, flutter_read,
                     flutter_context);

      if (rebind_flutter_target && self->egl_image != EGL_NO_IMAGE_KHR) {
        self->flutter_context = flutter_context;
        GLint prev_flutter_tex = 0;
        glGetIntegerv(GL_TEXTURE_BINDING_2D, &prev_flutter_tex);
        if (self->name == 0) {
          glGenTextures(1, &self->name);
          glBindTexture(GL_TEXTURE_2D, self->name);
          glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
          glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
          glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
          glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        } else {
          glBindTexture(GL_TEXTURE_2D, self->name);
        }
        pfn_glEGLImageTargetTexture2DOES(GL_TEXTURE_2D, self->egl_image);
        glBindTexture(GL_TEXTURE_2D, (GLuint)prev_flutter_tex);
        notify_resize = TRUE;
      }

      if (fence != EGL_NO_SYNC_KHR) {
        pfn_eglWaitSyncKHR(flutter_display, fence, 0);
        pfn_eglDestroySyncKHR(flutter_display, fence);
      }
    }
  }

  if (self->name != 0) {
    *target = GL_TEXTURE_2D;
    *name = self->name;
    *width = self->current_width;
    *height = self->current_height;
  } else {
    ensure_dummy_texture(self);
    *target = GL_TEXTURE_2D;
    *name = self->dummy_name;
    *width = 1;
    *height = 1;
  }

  video_output_unlock_gl(video_output);

  if (notify_resize) {
    video_output_notify_texture_update(video_output);
  }
  return TRUE;
}
