// Patched for Kineo (Flutter 3.38+ / Wayland / NVIDIA non-blocking EGL pipeline)
// Based on media_kit_video (MIT License, Copyright © 2021 & onwards Hitesh Kumar Saini).

#ifndef VIDEO_OUTPUT_H_
#define VIDEO_OUTPUT_H_

#include <epoxy/egl.h>
#include <flutter_linux/flutter_linux.h>

#include "mpv/client.h"
#include "mpv/render.h"
#include "mpv/render_gl.h"

typedef struct _VideoOutputConfiguration {
  gint64 width;
  gint64 height;
  bool enable_hardware_acceleration;

  _VideoOutputConfiguration(gint64 width = 0,
                            gint64 height = 0,
                            bool enable_hardware_acceleration = true)
      : width(width),
        height(height),
        enable_hardware_acceleration(enable_hardware_acceleration) {}
} VideoOutputConfiguration;

typedef void (*TextureUpdateCallback)(gint64 id,
                                      gint64 width,
                                      gint64 height,
                                      gpointer context);

#define VIDEO_OUTPUT_TYPE (video_output_get_type())

G_DECLARE_FINAL_TYPE(VideoOutput,
                     video_output,
                     VIDEO_OUTPUT,
                     VIDEO_OUTPUT,
                     GObject)

#define VIDEO_OUTPUT(obj) \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), video_output_get_type(), VideoOutput))

VideoOutput* video_output_new(FlTextureRegistrar* texture_registrar,
                              FlView* view,
                              gint64 handle,
                              VideoOutputConfiguration configuration);

void video_output_set_texture_update_callback(
    VideoOutput* self,
    TextureUpdateCallback texture_update_callback,
    gpointer texture_update_callback_context);

void video_output_set_size(VideoOutput* self, gint64 width, gint64 height);

mpv_render_context* video_output_get_render_context(VideoOutput* self);

EGLDisplay video_output_get_egl_display(VideoOutput* self);

EGLContext video_output_get_egl_context(VideoOutput* self);

EGLSurface video_output_get_egl_surface(VideoOutput* self);

guint8* video_output_get_pixel_buffer(VideoOutput* self);

gboolean video_output_copy_sw_buffer(VideoOutput* self,
                                     const guint8** out_buffer,
                                     guint32* out_width,
                                     guint32* out_height);

gboolean video_output_is_destroyed(VideoOutput* self);

gboolean video_output_peek_new_frame(VideoOutput* self);

gboolean video_output_consume_new_frame(VideoOutput* self);

void video_output_get_dimensions(VideoOutput* self,
                                 gint64* out_width,
                                 gint64* out_height,
                                 gboolean refresh_from_mpv);

void video_output_lock_gl(VideoOutput* self);

void video_output_unlock_gl(VideoOutput* self);

gint64 video_output_get_width(VideoOutput* self);

gint64 video_output_get_height(VideoOutput* self);

gint64 video_output_get_texture_id(VideoOutput* self);

void video_output_notify_texture_update(VideoOutput* self);

#endif  // VIDEO_OUTPUT_H_
