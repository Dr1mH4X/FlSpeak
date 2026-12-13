//! DeepFilterNet3 ONNX 压缩权重包（静态内嵌独立 crate，避免修改 `core/audio` 触发 8 MB 资产重编）。

/// 上游 `DeepFilterNet3_onnx.tar.gz` 压缩归档字节切片（MIT / Apache-2.0）。
pub const DF3_MODEL_TAR_GZ: &[u8] = include_bytes!("../assets/DeepFilterNet3_onnx.tar.gz");

/// 随仓库锁定版本的权重包 SHA-256 摘要，用于校验归档完整性。
pub const DF3_MODEL_SHA256: &str =
    "c94d91f70911001c946e0fabb4aa9adc37045f45a03b56008cb0c8244cb63616";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn embedded_tarball_has_gzip_magic_and_expected_size() {
        assert_eq!(DF3_MODEL_TAR_GZ.len(), 7_983_136);
        assert_eq!(&DF3_MODEL_TAR_GZ[..2], &[0x1f, 0x8b]);
        assert_eq!(DF3_MODEL_SHA256.len(), 64);
    }
}
