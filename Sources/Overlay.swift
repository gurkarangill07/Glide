import AppKit
import SwiftUI

extension CGPoint {
    var appKit: CGPoint { CGPoint(x:x,y:CGDisplayBounds(CGMainDisplayID()).height-y) }
}

@MainActor final class Overlays {
    private var windows: [NSWindow] = []
    func clear() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }
    func show(_ a:Action, frame:Observation, preview:Bool) {
        guard let screen = NSScreen.screens.first(where:{ $0.displayID == frame.displayID }) else { return }
        if windows.count >= 8 { windows.removeFirst().orderOut(nil) }
        let w = NSWindow(contentRect:screen.frame,styleMask:.borderless,backing:.buffered,defer:false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle,.stationary]
        w.isReleasedWhenClosed = false
        let mark = Annotation(action:a,preview:preview,size:screen.frame.size)
        let view = NSHostingView(rootView:mark)
        view.sizingOptions = []
        w.contentView = view
        w.setFrame(screen.frame,display:true)
        w.orderFrontRegardless()
        windows.append(w)
    }
}

struct Annotation: View {
    let action: Action
    let preview: Bool
    let size: CGSize
    var accent: Color {
        if preview { return .orange }
        switch action.color {
        case "purple": return .purple
        case "pink": return .pink
        case "orange": return .orange
        case "green": return .mintDot
        default: return Color(red:0.24,green:0.66,blue:1)
        }
    }
    func point(_ x:Int?,_ y:Int?) -> CGPoint {
        CGPoint(x:size.width * CGFloat(x ?? 0)/1000,y:size.height * CGFloat(y ?? 0)/1000)
    }
    var body: some View {
        let origin = point(action.x,action.y)
        let end = point(action.x2,action.y2)
        let caption = (preview ? action.label ?? action.kind.capitalized : action.text ?? action.label ?? "").clipped(100)
        let badgeWidth = min(256, max(74,CGFloat(caption.count * 8 + 28)))
        ZStack(alignment:.topLeading) {
            Canvas { context,_ in
                let style = StrokeStyle(lineWidth:3.5,lineCap:.round,lineJoin:.round)
                func line(_ shape: Path) {
                    context.stroke(shape,with:.color(.black.opacity(0.42)),style:StrokeStyle(lineWidth:6,lineCap:.round,lineJoin:.round))
                    context.stroke(shape,with:.color(accent),style:style)
                }
                switch action.kind {
                case "box":
                    line(Path(roundedRect:CGRect(x:min(origin.x,end.x),y:min(origin.y,end.y),
                                                width:abs(origin.x-end.x),height:abs(origin.y-end.y)),cornerRadius:7))
                case "arrow","drag":
                    var arrow = Path()
                    arrow.move(to:origin); arrow.addLine(to:end)
                    let angle = atan2(end.y-origin.y,end.x-origin.x)
                    for offset in [-0.5,0.5] {
                        arrow.move(to:end)
                        arrow.addLine(to:CGPoint(x:end.x-16*cos(angle+offset),y:end.y-16*sin(angle+offset)))
                    }
                    line(arrow)
                case "note": break
                default:
                    let r: CGFloat = action.kind == "circle" ? 27 : 15
                    let ring = Path(ellipseIn:CGRect(x:origin.x-r,y:origin.y-r,width:r*2,height:r*2))
                    line(ring)
                    if action.kind != "circle" {
                        context.fill(Path(ellipseIn:CGRect(x:origin.x-3,y:origin.y-3,width:6,height:6)),with:.color(accent))
                    }
                }
            }
            if !caption.isEmpty {
                Text(caption).font(.system(size:13,weight:.semibold)).lineLimit(4)
                    .foregroundStyle(.white).padding(.horizontal,10).padding(.vertical,7)
                    .frame(maxWidth:badgeWidth).background(Color.night,in:RoundedRectangle(cornerRadius:11))
                    .overlay(RoundedRectangle(cornerRadius:11).stroke(accent,lineWidth:1.5)).shadow(radius:5,y:2)
                    .position(x:max(badgeWidth/2+6,min(size.width-badgeWidth/2-6,origin.x)),
                              y:max(48,min(size.height-48,origin.y + (origin.y > 110 ? -66 : 66))))
            }
        }.frame(width:size.width,height:size.height)
    }
}
