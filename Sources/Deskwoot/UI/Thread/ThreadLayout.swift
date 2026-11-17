#if canImport(UIKit)
import UIKit

/// The thread's one column layout. Every row's height is exact (asked from
/// the thread, which caches it per row and width), so the content height
/// is known at once: the end stays where it is, nothing jumps when rows
/// come in, and scrolling never measures. New rows fade up 6 pt (160 ms);
/// rows that were already there never animate in.
final class ThreadLayout: UICollectionViewLayout {
    /// Height of the row at an index for a width, and its spacing above and below.
    var metrics: ((IndexPath, CGFloat) -> (height: CGFloat, top: CGFloat, bottom: CGFloat))?
    /// Paddings of the thread (design 2.9: 18 / 16 / 14).
    var insets = UIEdgeInsets(top: 18, left: 16, bottom: 14, right: 16)
    /// Index paths that fade in with the next update.
    var animatedInserts: Set<IndexPath> = []

    private var frames: [CGRect] = []
    private var contentHeight: CGFloat = 0
    private var preparedWidth: CGFloat = 0

    override func prepare() {
        super.prepare()
        guard let collectionView, let metrics else { return }
        let width = collectionView.bounds.width - insets.left - insets.right
        preparedWidth = collectionView.bounds.width
        let count = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
        frames.removeAll(keepingCapacity: true)
        var y = insets.top
        for index in 0..<count {
            let m = metrics(IndexPath(item: index, section: 0), width)
            y += m.top
            frames.append(CGRect(x: insets.left, y: y, width: width, height: m.height))
            y += m.height + m.bottom
        }
        contentHeight = y + insets.bottom
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: collectionView?.bounds.width ?? 0, height: contentHeight)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard !frames.isEmpty else { return [] }
        // Binary search the first row that reaches into the rectangle.
        var low = 0
        var high = frames.count - 1
        while low < high {
            let mid = (low + high) / 2
            if frames[mid].maxY < rect.minY { low = mid + 1 } else { high = mid }
        }
        var result: [UICollectionViewLayoutAttributes] = []
        var index = low
        while index < frames.count, frames[index].minY <= rect.maxY {
            result.append(attributes(at: index))
            index += 1
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard frames.indices.contains(indexPath.item) else { return nil }
        return attributes(at: indexPath.item)
    }

    private func attributes(at index: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
        attributes.frame = frames[index]
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != preparedWidth
    }

    override func initialLayoutAttributesForAppearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let attributes = layoutAttributesForItem(at: itemIndexPath)?.copy() as? UICollectionViewLayoutAttributes else { return nil }
        if animatedInserts.contains(itemIndexPath) && !UIAccessibility.isReduceMotionEnabled {
            attributes.alpha = 0
            attributes.transform = CGAffineTransform(translationX: 0, y: 6)
        }
        return attributes
    }

    override func finalLayoutAttributesForDisappearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let attributes = super.finalLayoutAttributesForDisappearingItem(at: itemIndexPath)?.copy() as? UICollectionViewLayoutAttributes
        attributes?.alpha = 0
        return attributes
    }

    /// The frame of a row (for scrolling to it).
    func frame(at index: Int) -> CGRect? {
        frames.indices.contains(index) ? frames[index] : nil
    }
}
#endif
