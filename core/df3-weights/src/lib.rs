//! 静态内嵌 DeepFilterNet3（48 kHz）上游 ONNX 权重归档（独立零依赖 crate 以保 `core/audio` 增量编译速度）。
//!
//! 资产为 Rikorose/DeepFilterNet（MIT / Apache-2.0）的 `DeepFilterNet3_onnx.tar.gz`，
//! SHA-256 为 `c94d91f70911001c946e0fabb4aa9adc37045f45a03b56008cb0c8244cb63616`，署名见 `assets/THIRD_PARTY_NOTICES.txt`。

/// 内嵌的 `DeepFilterNet3_onnx.tar.gz` 原始字节（包含 `enc.onnx`、`erb_dec.onnx`、`df_dec.onnx` 与 `config.ini`）。
pub const DF3_MODEL_TAR_GZ: &[u8] = include_bytes!("../assets/DeepFilterNet3_onnx.tar.gz");

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn embedded_df3_archive_has_expected_gzip_header_and_size() {
        assert!(DF3_MODEL_TAR_GZ.len() > 7_000_000);
        assert_eq!(&DF3_MODEL_TAR_GZ[..2], &[0x1f, 0x8b]);
    }
}
