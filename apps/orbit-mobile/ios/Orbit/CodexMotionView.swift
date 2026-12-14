import SwiftUI
import ImageIO

// One still sheet for the entire transcript. The current action and a plan
// check can play together. Decode off the main actor, including after eviction.
private actor CodexSheets {
    struct Entry: Decodable {
        let frames: Int
        let poster: Int
        let loop: Bool
    }

    static let shared = CodexSheets()
    private let cache = NSCache<NSString, CGImage>()
    private lazy var entries: [String: Entry] = {
        guard let url = resource("index", "json"), let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }()
    // Some actions share a resting pose. Count rows from the highest slot.
    private lazy var posterRows = (entries.values.map(\.poster).max() ?? 0) / 5 + 1

    private init() {
        cache.totalCostLimit = 20 * 1024 * 1024
    }

    private func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "codex-status")
    }

    func sheet(_ motion: CodexMotion, animate: Bool) -> (CGImage, Entry)? {
        guard let entry = entries[motion.rawValue], (1...150).contains(entry.frames),
              entry.poster >= 0 else { return nil }
        let name = animate ? motion.rawValue : "posters"
        if let image = cache.object(forKey: name as NSString) { return (image, entry) }
        guard !Task.isCancelled, let url = resource(name, "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == (animate ? 1500 : 750),
              image.height == (animate ? (entry.frames + 9) / 10 : posterRows) * 120 else { return nil }
        cache.setObject(image, forKey: name as NSString, cost: image.bytesPerRow * image.height)
        return (image, entry)
    }
}

struct CodexMotionView: UIViewRepresentable {
    let motion: CodexMotion
    let fallback: String
    let active: Bool
    var planCompleted: Int? = nil

    func makeUIView(context: Context) -> Player { Player(frame: .zero) }

    func updateUIView(_ view: Player, context: Context) {
        view.configure(motion, fallback: fallback, active: active, planCompleted: planCompleted)
    }

    // Animate only the mask's texture coordinates. No SwiftUI list or text updates
    // are needed for a frame, and a stopped one-shot naturally shows its last frame.
    final class Player: UIView {
        private let sprite = CALayer()
        private let symbol = UIImageView()
        private var loading: Task<Void, Never>?
        private var motion: CodexMotion?
        private var active = false
        private var played = false
        private var planCompleted: Int?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            isUserInteractionEnabled = false
            symbol.tintColor = .secondaryLabel
            symbol.contentMode = .scaleAspectFit
            addSubview(symbol)
        }

        required init?(coder: NSCoder) { return nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            symbol.frame = CGRect(x: bounds.midX - 9, y: bounds.midY - 9, width: 18, height: 18)
            sprite.frame = bounds
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            refresh()
        }

        func configure(_ next: CodexMotion, fallback: String, active: Bool, planCompleted: Int?) {
            guard next != motion || self.active != active || self.planCompleted != planCompleted else { return }
            if let count = planCompleted {
                // The player is keyed by turn. Mounts and restored plans start still.
                // A long plan can advance several times with the same artwork.
                let advanced = count > (self.planCompleted ?? count)
                played = !(advanced && self.active && active && window != nil)
            } else if motion != next {
                played = false
            }
            if motion != next {
                symbol.image = UIImage(systemName: fallback)
                motion = next
            }
            self.planCompleted = planCompleted
            self.active = active
            refresh()
        }

        private func refresh() {
            loading?.cancel()
            sprite.removeAllAnimations()
            sprite.contents = nil
            layer.mask = nil
            backgroundColor = .clear
            symbol.isHidden = false
            guard window != nil, let motion else { return }
            let animate = active && !played
            loading = Task { [weak self] in
                guard let (poster, entry) = await CodexSheets.shared.sheet(motion, animate: false),
                      !Task.isCancelled else { return }
                self?.display(poster, entry: entry, animate: false)
                guard animate, let (image, _) = await CodexSheets.shared.sheet(motion, animate: true),
                      !Task.isCancelled else { return }
                self?.display(image, entry: entry, animate: true)
            }
        }

        private func display(_ image: CGImage, entry: CodexSheets.Entry, animate: Bool) {
            let cols = animate ? 10 : 5
            let rows = image.height / 120
            func rect(_ index: Int) -> CGRect {
                CGRect(x: CGFloat(index % cols) / CGFloat(cols), y: CGFloat(index / cols) / CGFloat(rows),
                       width: 1 / CGFloat(cols), height: 1 / CGFloat(rows))
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            symbol.isHidden = true
            backgroundColor = .secondaryLabel
            sprite.contents = image
            sprite.frame = bounds
            sprite.contentsRect = rect(animate ? entry.frames - 1 : entry.poster)
            layer.mask = sprite
            if animate {
                let animation = CAKeyframeAnimation(keyPath: "contentsRect")
                animation.calculationMode = .discrete
                animation.values = (0..<entry.frames).map { NSValue(cgRect: rect($0)) }
                animation.duration = Double(entry.frames) / 24
                animation.repeatCount = entry.loop ? .infinity : 1
                sprite.add(animation, forKey: "frames")
                played = !entry.loop
            }
            CATransaction.commit()
        }
    }
}
