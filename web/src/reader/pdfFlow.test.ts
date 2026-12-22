import { expect, it } from 'vitest'
import shared from '../../../design/pdf-text.json'
import { flowText } from './pdfFlow'

it.each(shared.cases)('$name', ({ lines, paragraphs }) => {
  expect(flowText(lines.join('\n'))).toEqual(paragraphs)
})
