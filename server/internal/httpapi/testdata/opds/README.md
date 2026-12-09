Synthetic offline fixtures for OPDS downloads and RAR page streaming. These
copies of the desktop reader fixtures let the HTTP API tests run without the
desktop project, a sample library download, or an archive generator. The EPUB
and PDF were produced by the sample-library writers. The RAR5 archive holds
generated images and ComicInfo metadata only.

`scanned.pdf` stands in for a scanned book: two pages of grey rectangles and no
text layer, made with Ghostscript, for PDF search in one book (PR-4).
