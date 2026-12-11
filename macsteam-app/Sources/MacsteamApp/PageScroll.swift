// Vertical page scrolling shared by panes whose content can outgrow the window.
import AppKit

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// A vertical scroll view whose flipped document view is as wide as the viewport and at
// least as tall. Pin content inside `document` with Auto Layout and give it no fixed
// height: the page grows with its content and scrolls only when it must.
@MainActor
func makePageScroll() -> (scroll: NSScrollView, document: FlippedView) {
    let scroll = makeScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    let document = FlippedView()
    document.translatesAutoresizingMaskIntoConstraints = false
    scroll.documentView = document

    let clip = scroll.contentView
    // A weak pull toward the smallest height keeps a short page from growing past the
    // viewport, without making the viewport (and so the window) grow to fit the page.
    let fill = document.heightAnchor.constraint(equalToConstant: 0)
    fill.priority = NSLayoutConstraint.Priority(100)
    NSLayoutConstraint.activate([
        document.topAnchor.constraint(equalTo: clip.topAnchor),
        document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
        document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
        document.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor),
        fill,
    ])
    return (scroll, document)
}
