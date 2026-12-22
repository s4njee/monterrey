/** A highlight's colour on a light page and on a dark one. */
export const tints: Record<string, [string, string]> = {
  paper: ['#F0D9B8', '#523720'], rose: ['#F2CBC0', '#69423D'],
  sage: ['#D5E1B9', '#405139'], lavender: ['#E3D4EE', '#594865'],
}
/** Over a PDF's page the colour is laid on the drawing, so it's stronger and see-through. */
export const pdfTints: Record<string, [string, string]> = {
  paper: ['rgb(247 199 55 / 45%)', 'rgb(224 160 74 / 38%)'], rose: ['rgb(240 130 110 / 42%)', 'rgb(230 120 105 / 40%)'],
  sage: ['rgb(150 195 80 / 42%)', 'rgb(140 185 90 / 38%)'], lavender: ['rgb(180 135 225 / 40%)', 'rgb(170 130 215 / 42%)'],
}
