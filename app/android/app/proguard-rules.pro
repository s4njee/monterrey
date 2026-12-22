# PdfPages.kt sets these fields and calls this method by name, and stands in
# for the listener's type (B6.1, B6.4, B6.6).
-keep interface org.readium.adapter.pdfium.navigator.PdfiumDocumentFragment$Listener { *; }
-keepclassmembers class org.readium.adapter.pdfium.navigator.PdfiumDocumentFragment {
    private final org.readium.adapter.pdfium.navigator.PdfiumDocumentFragment$Listener listener;
    private final void reset(int);
}
-keepclassmembers class com.github.barteksc.pdfviewer.PDFView {
    private com.github.barteksc.pdfviewer.DragPinchManager dragPinchManager;
    private com.shockwave.pdfium.PdfiumCore pdfiumCore;
}
