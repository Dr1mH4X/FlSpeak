mod avatars;
mod cache;
mod channel_images;
mod cloud_image;
mod icons;
mod image_upload;
mod images;
mod progress;
mod self_avatar;

pub use avatars::MAX_AVATAR_BYTES;
pub use cache::configure_cache_root;
pub use cloud_image::{
    CLOUD_API_ORIGIN, CLOUD_MAX_EDGE_PX, CLOUD_MAX_IMAGE_BYTES, CLOUD_PUBLIC_ORIGIN,
    CLOUD_WEBP_QUALITY, CloudImageUploader, CloudQuotaStatus, check_cloud_image_quota,
    prepare_cloud_image, upload_cloud_image, upload_cloud_image_with_progress,
    validate_cloud_public_url,
};
pub use image_upload::{
    HttpPutUploader, ImageUploader, TsServerUploader, upload_image, upload_image_with_progress,
    validate_image_host,
};
pub use images::{
    FetchImageOptions, ImageError, MAX_IMAGE_BYTES, fetch_image, fetch_image_with_options,
    fetch_image_with_progress,
};
pub use progress::ProgressCallback;

pub(crate) use avatars::{
    AvatarDiskQueue, is_supported_image as is_supported_avatar_image,
    validate_size as validate_avatar_size,
};
pub(crate) use channel_images::{
    CHANNEL_IMAGES_SUBDIR, ChannelImageDiskQueue, decode_channel_image_path, format_tsfile_uri,
    generate_chat_image_filename, is_supported_raster_image, raster_image_format,
};
pub(crate) use icons::{IconCache, IconDiskQueue};
pub(crate) use images::clear_remote_image_cache;
pub(crate) use progress::{ProgressThrottle, chunked_upload_body};

#[cfg(test)]
pub(crate) use avatars::{load_hit as load_avatar_hit, save as save_avatar};
#[cfg(test)]
pub(crate) use self_avatar::{
    load as load_self_avatar_snapshot, save as save_self_avatar_snapshot,
};
