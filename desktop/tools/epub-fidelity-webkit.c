/* Test-only WebKit snapshot driver. Build as a standalone web view or preload
 * into the installed desktop binary. Nothing is included in Monterrey. */
#define _GNU_SOURCE
#include <stdint.h>
#include <webkit2/webkit2.h>
#ifdef FIDELITY_PRELOAD
#include <dlfcn.h>
#endif

static int status = 1;

static void resource_failed(WebKitWebResource *resource, GError *error, gpointer unused)
{
    (void)unused;
    g_printerr("FIDELITY_RESOURCE %s: %s\n", webkit_web_resource_get_uri(resource), error->message);
}

static void resource_started(WebKitWebView *view, WebKitWebResource *resource, WebKitURIRequest *request, gpointer unused)
{
    (void)view;
    (void)request;
    (void)unused;
    g_signal_connect(resource, "failed", G_CALLBACK(resource_failed), NULL);
}

static void stop(const char *error)
{
    if (error)
        g_printerr("FIDELITY_FAIL %s\n", error);
    else
        status = 0;
#ifndef FIDELITY_PRELOAD
    gtk_main_quit();
#endif
}

static unsigned painted_pixels(cairo_surface_t *surface, uint32_t color)
{
    if (cairo_surface_get_type(surface) != CAIRO_SURFACE_TYPE_IMAGE)
        return 0;
    cairo_surface_flush(surface);
    const unsigned char *data = cairo_image_surface_get_data(surface);
    int stride = cairo_image_surface_get_stride(surface);
    int width = cairo_image_surface_get_width(surface);
    int height = cairo_image_surface_get_height(surface);
    unsigned count = 0;
    for (int y = 0; y < height; y++) {
        const uint32_t *row = (const uint32_t *)(data + y * stride);
        for (int x = 0; x < width; x++)
            if ((row[x] & 0xffffff) == color)
                count++;
    }
    return count;
}

static void snapshot(GObject *object, GAsyncResult *result, gpointer user_data)
{
    g_autofree char *report = user_data;
    g_autoptr(GError) error = NULL;
    cairo_surface_t *image = webkit_web_view_get_snapshot_finish(WEBKIT_WEB_VIEW(object), result, &error);
    if (!image) {
        stop(error->message);
        return;
    }
    cairo_status_t wrote = cairo_surface_write_to_png(image, g_getenv("FIDELITY_PNG"));
    gboolean art = g_strcmp0(g_getenv("FIDELITY_CASE"), "composition") != 0 ||
        (painted_pixels(image, 0xbc4f26) >= 128 && painted_pixels(image, 0x226481) >= 128);
    cairo_surface_destroy(image);
    if (wrote != CAIRO_STATUS_SUCCESS) {
        stop(cairo_status_to_string(wrote));
        return;
    }
    if (!art) {
        stop("The snapshot lacks the authored SVG fills");
        return;
    }
    g_print("FIDELITY_RESULT %s\n", report);
    stop(NULL);
}

static void completed(GObject *object, GAsyncResult *result, gpointer unused)
{
    (void)unused;
    g_autoptr(GError) error = NULL;
    g_autoptr(JSCValue) value = webkit_web_view_call_async_javascript_function_finish(
        WEBKIT_WEB_VIEW(object), result, &error);
    if (error) {
        stop(error->message);
        return;
    }
    g_autofree char *report = jsc_value_to_string(value);
    if (g_str_equal(report, "boot"))
        return;
    webkit_web_view_get_snapshot(WEBKIT_WEB_VIEW(object), WEBKIT_SNAPSHOT_REGION_VISIBLE,
        WEBKIT_SNAPSHOT_OPTIONS_NONE, NULL, snapshot, g_steal_pointer(&report));
}

static void loaded(WebKitWebView *view, WebKitLoadEvent event, gpointer unused)
{
    (void)unused;
    const char *uri = webkit_web_view_get_uri(view);
    if (event != WEBKIT_LOAD_FINISHED || !uri ||
        g_strcmp0(g_object_get_data(G_OBJECT(view), "fidelity-uri"), uri) == 0)
        return;
#ifdef FIDELITY_PRELOAD
    if (!g_str_has_prefix(uri, "monterrey://localhost/"))
        return;
    const char *surface = "desktop";
#else
    const char *surface = "web";
#endif
    g_object_set_data_full(G_OBJECT(view), "fidelity-uri", g_strdup(uri), g_free);
    GtkWidget *window = gtk_widget_get_toplevel(GTK_WIDGET(view));
    if (GTK_IS_WINDOW(window))
        gtk_window_resize(GTK_WINDOW(window), 1000, 1040);

    g_autofree char *source = NULL;
    g_autoptr(GError) error = NULL;
    gsize length = 0;
    if (!g_file_get_contents(g_getenv("FIDELITY_SCRIPT"), &source, &length, &error)) {
        stop(error->message);
        return;
    }
    GVariantDict args;
    g_variant_dict_init(&args, NULL);
    const char *password = g_getenv("FIDELITY_PASSWORD");
    g_autofree char *engine = g_strdup_printf("%u.%u.%u", webkit_get_major_version(),
        webkit_get_minor_version(), webkit_get_micro_version());
    g_variant_dict_insert(&args, "surface", "s", surface);
    g_variant_dict_insert(&args, "scenario", "s", g_getenv("FIDELITY_CASE"));
    g_variant_dict_insert(&args, "password", "s", password ? password : "");
    g_variant_dict_insert(&args, "engine", "s", engine);
    g_autoptr(GVariant) arguments = g_variant_ref_sink(g_variant_dict_end(&args));
    webkit_web_view_call_async_javascript_function(view, source, length, arguments,
        NULL, "file:///epub-fidelity.js", NULL, completed, NULL);
}

#ifdef FIDELITY_PRELOAD
void webkit_web_view_load_uri(WebKitWebView *view, const char *uri)
{
    void (*load)(WebKitWebView *, const char *) = dlsym(RTLD_NEXT, "webkit_web_view_load_uri");
    if (!load)
        g_error("Unable to resolve WebKit load_uri");
    if (!g_object_get_data(G_OBJECT(view), "fidelity-connected")) {
        g_object_set_data(G_OBJECT(view), "fidelity-connected", GINT_TO_POINTER(1));
        g_signal_connect(view, "load-changed", G_CALLBACK(loaded), NULL);
        g_signal_connect(view, "resource-load-started", G_CALLBACK(resource_started), NULL);
    }
    load(view, uri);
}
#else
int main(int argc, char **argv)
{
    if (argc != 2)
        g_error("Pass the loopback Monterrey web URL.");
    gtk_init(&argc, &argv);
    GtkWidget *window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    GtkWidget *view = webkit_web_view_new();
    gtk_window_set_default_size(GTK_WINDOW(window), 1000, 1040);
    gtk_container_add(GTK_CONTAINER(window), view);
    g_signal_connect(window, "destroy", G_CALLBACK(gtk_main_quit), NULL);
    g_signal_connect(view, "load-changed", G_CALLBACK(loaded), NULL);
    g_signal_connect(view, "resource-load-started", G_CALLBACK(resource_started), NULL);
    gtk_widget_show_all(window);
    webkit_web_view_load_uri(WEBKIT_WEB_VIEW(view), argv[1]);
    gtk_main();
    return status;
}
#endif
