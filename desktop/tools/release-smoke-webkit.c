/* Drive the installed Linux build from outside Monterrey. Nothing here is
 * compiled into the app or copied into the package under test. */
#include <dlfcn.h>
#include <webkit2/webkit2.h>

static void completed(GObject *object, GAsyncResult *result, gpointer unused)
{
    (void)unused;
    g_autoptr(GError) error = NULL;
    g_autoptr(JSCValue) value = webkit_web_view_call_async_javascript_function_finish(
        WEBKIT_WEB_VIEW(object), result, &error);
    if (error) {
        g_printerr("RELEASE_SMOKE_FAIL %s\n", error->message);
        return;
    }
    g_autofree char *message = jsc_value_to_string(value);
    g_print("RELEASE_SMOKE_RESULT %s\n", message);
}

static void loaded(WebKitWebView *view, WebKitLoadEvent event, gpointer unused)
{
    (void)unused;
    const char *uri = webkit_web_view_get_uri(view);
    if (event != WEBKIT_LOAD_FINISHED || !uri || !g_str_has_prefix(uri, "monterrey://localhost/") ||
        g_object_get_data(G_OBJECT(view), "release-smoke-ran"))
        return;
    g_object_set_data(G_OBJECT(view), "release-smoke-ran", GINT_TO_POINTER(1));
    if (g_strcmp0(g_getenv("RELEASE_SMOKE_PHASE"), "guard") == 0)
        g_print("WebKitGTK %u.%u.%u\n", webkit_get_major_version(),
            webkit_get_minor_version(), webkit_get_micro_version());

    g_autofree char *source = NULL;
    g_autoptr(GError) error = NULL;
    gsize length = 0;
    if (!g_file_get_contents("/probe/release-smoke.js", &source, &length, &error)) {
        g_printerr("RELEASE_SMOKE_FAIL %s\n", error->message);
        return;
    }
    GVariantDict args;
    g_variant_dict_init(&args, NULL);
    g_variant_dict_insert(&args, "kind", "s", g_getenv("RELEASE_SMOKE_FORMAT"));
    g_variant_dict_insert(&args, "phase", "s", g_getenv("RELEASE_SMOKE_PHASE"));
    g_variant_dict_insert(&args, "readerKeys", "s", g_strcmp0(g_getenv("RELEASE_SMOKE_KEYS"), "1") == 0 ? "1" : "0");
    g_variant_dict_insert(&args, "bookmarks", "s", g_strcmp0(g_getenv("RELEASE_SMOKE_BOOKMARKS"), "1") == 0 ? "1" : "0");
    g_variant_dict_insert(&args, "desktopNotes", "s",
        g_strcmp0(g_getenv("RELEASE_SMOKE_DESKTOP_NOTES"), "1") == 0 ? "1" : "0");
    g_variant_dict_insert(&args, "pdfFeatures", "s",
        g_strcmp0(g_getenv("RELEASE_SMOKE_PDF"), "1") == 0 ? "1" : "0");
    g_autoptr(GVariant) arguments = g_variant_ref_sink(g_variant_dict_end(&args));
    webkit_web_view_call_async_javascript_function(view, source, length, arguments,
        NULL, "file:///probe/release-smoke.js", NULL, completed, NULL);
}

void webkit_web_view_load_uri(WebKitWebView *view, const char *uri)
{
    void (*load)(WebKitWebView *, const char *) = dlsym(RTLD_NEXT, "webkit_web_view_load_uri");
    if (!load)
        g_error("Unable to resolve WebKit's load_uri: %s", dlerror());
    if (!g_object_get_data(G_OBJECT(view), "release-smoke-connected")) {
        g_object_set_data(G_OBJECT(view), "release-smoke-connected", GINT_TO_POINTER(1));
        g_signal_connect(view, "load-changed", G_CALLBACK(loaded), NULL);
    }
    load(view, uri);
}
