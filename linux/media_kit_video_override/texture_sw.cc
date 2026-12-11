// Patched for Kineo (thread-safe double-buffered S/W pixel copy)
// Based on media_kit_video (MIT License, Copyright © 2021 & onwards Hitesh Kumar Saini).

#include "include/media_kit_video/texture_sw.h"

struct _TextureSW {
  FlPixelBufferTexture parent_instance;
  guint32 current_width;
  guint32 current_height;
  guint8 fallback_pixel[4];
  VideoOutput* video_output;
};

G_DEFINE_TYPE(TextureSW, texture_sw, fl_pixel_buffer_texture_get_type())

static void texture_sw_init(TextureSW* self) {
  self->current_width = 1;
  self->current_height = 1;
  self->fallback_pixel[0] = 0;
  self->fallback_pixel[1] = 0;
  self->fallback_pixel[2] = 0;
  self->fallback_pixel[3] = 255;
  self->video_output = nullptr;
}

static void texture_sw_dispose(GObject* object) {
  TextureSW* self = TEXTURE_SW(object);
  self->video_output = nullptr;
  G_OBJECT_CLASS(texture_sw_parent_class)->dispose(object);
}

static void texture_sw_class_init(TextureSWClass* klass) {
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels = texture_sw_copy_pixels;
  G_OBJECT_CLASS(klass)->dispose = texture_sw_dispose;
}

TextureSW* texture_sw_new(VideoOutput* video_output) {
  TextureSW* self = TEXTURE_SW(g_object_new(texture_sw_get_type(), nullptr));
  self->video_output = video_output;
  return self;
}

gboolean texture_sw_copy_pixels(FlPixelBufferTexture* texture,
                                const guint8** buffer,
                                guint32* width,
                                guint32* height,
                                GError** error) {
  (void)error;
  TextureSW* self = TEXTURE_SW(texture);
  VideoOutput* video_output = self->video_output;
  if (video_output == nullptr || video_output_is_destroyed(video_output)) {
    *buffer = self->fallback_pixel;
    *width = 1;
    *height = 1;
    return TRUE;
  }

  const guint8* ready_buf = nullptr;
  guint32 ready_w = 0;
  guint32 ready_h = 0;
  if (video_output_copy_sw_buffer(video_output, &ready_buf, &ready_w,
                                  &ready_h) &&
      ready_buf != nullptr && ready_w > 0 && ready_h > 0) {
    if (self->current_width != ready_w || self->current_height != ready_h) {
      self->current_width = ready_w;
      self->current_height = ready_h;
      video_output_notify_texture_update(video_output);
    }
    *buffer = ready_buf;
    *width = ready_w;
    *height = ready_h;
    return TRUE;
  }

  *buffer = self->fallback_pixel;
  *width = 1;
  *height = 1;
  return TRUE;
}
