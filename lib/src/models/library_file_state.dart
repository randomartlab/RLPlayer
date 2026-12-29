/// 单个音频文件的内容指纹，用来判断“这个文件有没有被替换”。
///
/// 只比路径、大小、修改时间是不够的：同一个文件的混音替换后，大小和
/// 时间戳都可能原样保留。抽样哈希（首尾各 64KB）参与比较，命中才算没变。
class LibraryFileState {
  const LibraryFileState({
    required this.path,
    required this.workRoot,
    required this.sizeBytes,
    required this.mtimeMs,
    required this.sampleHash,
    this.durationSeconds,
  });

  final String path;
  final String workRoot;
  final int sizeBytes;
  final int mtimeMs;
  final String sampleHash;
  final int? durationSeconds;
}
