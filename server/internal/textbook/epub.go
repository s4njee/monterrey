package textbook

import (
	"archive/zip"
	"fmt"
	"io"
	"strings"
	"time"
)

const style = `pre { white-space: pre-wrap; overflow-wrap: anywhere; }
table { border-collapse: collapse; }
td, th { border: 1px solid; padding: 0.25em 0.5em; text-align: start; vertical-align: top; }
img { max-width: 100%; }
`

const xhtml = `<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml"%s>
<head><title>%s</title>%s</head>
<body>
%s</body>
</html>
`

// WriteEPUB writes the book as an EPUB 3. id names it for good.
func (b *Book) WriteEPUB(w io.Writer, id string) error {
	z := zip.NewWriter(w)
	stamp := time.Date(2000, 1, 1, 0, 0, 0, 0, time.UTC) // the same book, the same file
	put := func(name string, method uint16, data []byte) error {
		f, err := z.CreateHeader(&zip.FileHeader{Name: name, Method: method, Modified: stamp})
		if err != nil {
			return err
		}
		_, err = f.Write(data)
		return err
	}
	lang := escape(b.Language)
	langAttr := ""
	if lang != "" {
		langAttr = ` lang="` + lang + `" xml:lang="` + lang + `"`
	} else {
		lang = "und"
	}

	var manifest, spine, nav strings.Builder
	for i, c := range b.Chapters {
		file := ChapterFile(i)
		fmt.Fprintf(&manifest, "    <item id=\"c%d\" href=\"%s\" media-type=\"application/xhtml+xml\"/>\n", i+1, file)
		fmt.Fprintf(&spine, "    <itemref idref=\"c%d\"/>\n", i+1)
		if c.Title != "" {
			fmt.Fprintf(&nav, "<li><a href=\"%s\">%s</a></li>\n", file, escape(c.Title))
		}
	}
	for i, img := range b.Images {
		fmt.Fprintf(&manifest, "    <item id=\"i%d\" href=\"%s\" media-type=\"%s\"/>\n", i+1, img.Name, img.Type)
	}
	creator := ""
	if b.Author != "" {
		creator = "    <dc:creator>" + escape(b.Author) + "</dc:creator>\n"
	}
	opf := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="id">` + escape(id) + `</dc:identifier>
    <dc:title>` + escape(b.Title) + `</dc:title>
` + creator + `    <dc:language>` + lang + `</dc:language>
    <meta property="dcterms:modified">2000-01-01T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="css" href="style.css" media-type="text/css"/>
` + manifest.String() + `  </manifest>
  <spine>
` + spine.String() + `  </spine>
</package>
`
	container := `<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="EPUB/package.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
`
	contents := fmt.Sprintf(xhtml, ` xmlns:epub="http://www.idpf.org/2007/ops"`+langAttr, escape(b.Title), "",
		"<nav epub:type=\"toc\"><ol>\n"+nav.String()+"</ol></nav>\n")

	if err := put("mimetype", zip.Store, []byte("application/epub+zip")); err != nil {
		return err
	}
	for _, f := range [][2]string{
		{"META-INF/container.xml", container}, {"EPUB/package.opf", opf}, {"EPUB/nav.xhtml", contents}, {"EPUB/style.css", style},
	} {
		if err := put(f[0], zip.Deflate, []byte(f[1])); err != nil {
			return err
		}
	}
	link := `<link rel="stylesheet" type="text/css" href="style.css"/>`
	for i, c := range b.Chapters {
		title := c.Title
		if title == "" {
			title = b.Title
		}
		if err := put("EPUB/"+ChapterFile(i), zip.Deflate, []byte(fmt.Sprintf(xhtml, langAttr, escape(title), link, c.HTML))); err != nil {
			return err
		}
	}
	for _, img := range b.Images {
		if err := put("EPUB/"+img.Name, zip.Store, img.Data); err != nil {
			return err
		}
	}
	return z.Close()
}
