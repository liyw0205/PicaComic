part of pica_reader;

class _ImageSelectionDialog extends StatelessWidget {
  const _ImageSelectionDialog({required this.indices, required this.providers});

  final List<int> indices;
  final Map<int, ImageProvider> providers;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('选择屏幕上的图片'.tl),
      contentPadding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      content: SizedBox(
        width: 420,
        height: MediaQuery.sizeOf(context).height * .6,
        child: ListView.separated(
          itemCount: indices.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (context, item) {
            final index = indices[item];
            return InkWell(
              key: ValueKey('image-selection-$index'),
              borderRadius: BorderRadius.circular(4),
              onTap: () => Navigator.of(context).pop(index),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Row(children: [
                  SizedBox(
                    width: 76,
                    height: 104,
                    child: Image(
                      image: providers[index]!,
                      fit: BoxFit.contain,
                      excludeFromSemantics: true,
                      frameBuilder: (_, child, frame, synchronous) =>
                          frame != null || synchronous
                              ? child
                              : const Center(
                                  child: SizedBox.square(
                                    dimension: 20,
                                    child: CircularProgressIndicator(),
                                  ),
                                ),
                      errorBuilder: (_, __, ___) =>
                          const Icon(Icons.broken_image_outlined, size: 32),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text('${'页码'.tl} ${index + 1}')),
                  const SizedBox(width: 8),
                  const Icon(Icons.chevron_right),
                ]),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('取消'.tl),
        ),
      ],
    );
  }
}
