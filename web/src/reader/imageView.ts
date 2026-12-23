// How far a picture is zoomed and moved in the full-screen viewer (B4.1).
export type View = { zoom: number; x: number; y: number }
export type Box = { width: number; height: number }

export const wholeView: View = { zoom: 1, x: 0, y: 0 }
export const closeUp = 2.5
const most = 8

/** Keeps the picture over the screen: an edge stops at the screen's edge, a small side stays centred. */
export function held(view: View, picture: Box, screen: Box): View {
  const hold = (offset: number, size: number, room: number) => {
    const spare = Math.max(0, (size * view.zoom - room) / 2)
    return Math.max(-spare, Math.min(spare, offset)) || 0
  }
  return { zoom: view.zoom, x: hold(view.x, picture.width, screen.width), y: hold(view.y, picture.height, screen.height) }
}

/** Zooms by a factor around a point, measured from the middle of the screen. */
export function zoomed(view: View, factor: number, at: { x: number; y: number }, picture: Box, screen: Box): View {
  const zoom = Math.max(1, Math.min(most, view.zoom * factor))
  const ratio = zoom / view.zoom
  return held({ zoom, x: at.x - (at.x - view.x) * ratio, y: at.y - (at.y - view.y) * ratio }, picture, screen)
}
