/* hlsdemux2's URI-source downloads, driven through uridecodebin3 with a file-backed source element
 * standing in for webkitwebsrc. No network I/O: the element serves "rig:" and "http:" URIs from
 * the directory in RIG_ROOT, by the last path component.
 *
 *   main <case>
 *     mapped            the application supplies a uri-mapper; a rig: manifest naming app: URIs plays
 *     local             no mapper; a file: manifest naming file: URIs plays
 *     remote-file       no mapper; an http: manifest naming a file: playlist has its download refused
 *     manifest-scheme   no mapper; a rig: manifest is an invalid manifest URI
 *     empty-playlist    mapper; a variant playlist with no data is a download error
 *     subtitle-seek     mapper; a seek while the subtitle playlist is loading, which then fails
 *     teardown-manifest mapper; the manifest reaches the demuxer while it goes from PAUSED to READY
 */
#include <gst/gst.h>
#include <gst/base/gstpushsrc.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static const gchar *rig_root;
static GMutex gate_lock;
static GCond gate_cond;
static gboolean gate_open;
static gint gate_waiters;
static gint mapper_calls;

typedef struct { GstPushSrc parent; gchar *uri; FILE *file; gboolean flushing; } RigSrc;
typedef struct { GstPushSrcClass parent_class; } RigSrcClass;
static void rig_src_uri_handler_init (gpointer iface, gpointer data);
G_DEFINE_TYPE_WITH_CODE (RigSrc, rig_src, GST_TYPE_PUSH_SRC,
    G_IMPLEMENT_INTERFACE (GST_TYPE_URI_HANDLER, rig_src_uri_handler_init));
static GstStaticPadTemplate rig_src_template =
GST_STATIC_PAD_TEMPLATE ("src", GST_PAD_SRC, GST_PAD_ALWAYS, GST_STATIC_CAPS_ANY);

static gboolean rig_src_start (GstBaseSrc * base)
{
  RigSrc *self = (RigSrc *) base;
  self->flushing = FALSE;
  return self->uri != NULL;
}

static gboolean rig_src_stop (GstBaseSrc * base)
{
  RigSrc *self = (RigSrc *) base;
  if (self->file)
    fclose (self->file);
  self->file = NULL;
  return TRUE;
}

static gboolean rig_src_unlock (GstBaseSrc * base)
{
  g_mutex_lock (&gate_lock);
  ((RigSrc *) base)->flushing = TRUE;
  g_cond_broadcast (&gate_cond);
  g_mutex_unlock (&gate_lock);
  return TRUE;
}

static gboolean rig_src_unlock_stop (GstBaseSrc * base)
{
  g_mutex_lock (&gate_lock);
  ((RigSrc *) base)->flushing = FALSE;
  g_mutex_unlock (&gate_lock);
  return TRUE;
}

static GstFlowReturn rig_src_create (GstPushSrc * push, GstBuffer ** buffer)
{
  RigSrc *self = (RigSrc *) push;
  guint8 data[4096];
  size_t n;

  if (!self->file) {
    const gchar *name = strrchr (self->uri, '/');
    gchar *path;

    /* A "gated" resource answers only once the test opens the gate */
    if (strstr (self->uri, "gated")) {
      g_mutex_lock (&gate_lock);
      gate_waiters++;
      while (!gate_open && !self->flushing)
        g_cond_wait (&gate_cond, &gate_lock);
      n = self->flushing;
      g_mutex_unlock (&gate_lock);
      if (n)
        return GST_FLOW_FLUSHING;
    }
    path = g_build_filename (rig_root, name ? name + 1 : self->uri, NULL);
    self->file = fopen (path, "rb");
    g_free (path);
    if (!self->file) {
      GST_ELEMENT_ERROR (self, RESOURCE, NOT_FOUND, ("not found"), ("%s", self->uri));
      return GST_FLOW_ERROR;
    }
  }
  n = fread (data, 1, sizeof data, self->file);
  if (n == 0)
    return GST_FLOW_EOS;
  *buffer = gst_buffer_new_memdup (data, n);
  return GST_FLOW_OK;
}

static void rig_src_finalize (GObject * object)
{
  g_free (((RigSrc *) object)->uri);
  G_OBJECT_CLASS (rig_src_parent_class)->finalize (object);
}

static void rig_src_class_init (RigSrcClass * klass)
{
  G_OBJECT_CLASS (klass)->finalize = rig_src_finalize;
  gst_element_class_add_static_pad_template (GST_ELEMENT_CLASS (klass), &rig_src_template);
  gst_element_class_set_static_metadata (GST_ELEMENT_CLASS (klass), "Rig source", "Source/Network",
      "Serves rig: and http: URIs from a directory", "AquaWebKit tests");
  GST_BASE_SRC_CLASS (klass)->start = rig_src_start;
  GST_BASE_SRC_CLASS (klass)->stop = rig_src_stop;
  GST_BASE_SRC_CLASS (klass)->unlock = rig_src_unlock;
  GST_BASE_SRC_CLASS (klass)->unlock_stop = rig_src_unlock_stop;
  GST_PUSH_SRC_CLASS (klass)->create = rig_src_create;
}

static void rig_src_init (RigSrc * self)
{
}

static GstURIType rig_src_uri_get_type (GType type) { return GST_URI_SRC; }
static const gchar *const *rig_src_uri_get_protocols (GType type)
{
  static const gchar *protocols[] = { "rig", "http", NULL };
  return protocols;
}
static gchar *rig_src_uri_get_uri (GstURIHandler * handler) { return g_strdup (((RigSrc *) handler)->uri); }
static gboolean rig_src_uri_set_uri (GstURIHandler * handler, const gchar * uri, GError ** error)
{
  RigSrc *self = (RigSrc *) handler;
  g_free (self->uri);
  self->uri = g_strdup (uri);
  return TRUE;
}
static void rig_src_uri_handler_init (gpointer iface, gpointer data)
{
  GstURIHandlerInterface *handler = iface;
  handler->get_type = rig_src_uri_get_type;
  handler->get_protocols = rig_src_uri_get_protocols;
  handler->get_uri = rig_src_uri_get_uri;
  handler->set_uri = rig_src_uri_set_uri;
}

/* The host's mapping: every URI loads through the rig source */
static gchar *map_uri (const gchar * uri)
{
  const gchar *rest = strstr (uri, "://");
  g_atomic_int_inc (&mapper_calls);
  return g_strconcat ("rig://", rest ? rest + 3 : uri, NULL);
}

typedef struct
{
  gboolean supply_mapper;
  gboolean hold_manifest;
  gint manifest_held;
  gint errors, text_ended, eos, async_done, refusals;
  gchar *error_text;
  GMutex lock;
  GCond cond;
} Run;

static GstBusSyncReply on_sync_message (GstBus * bus, GstMessage * message, gpointer user_data)
{
  Run *run = user_data;
  const gchar *type;

  switch (GST_MESSAGE_TYPE (message)) {
    case GST_MESSAGE_NEED_CONTEXT:
      /* The demuxer asks for the loader context as it starts on its manifest, on the thread that
       * delivered it. That thread stays here until the demuxer's PAUSED to READY has marked the
       * sink pad flushing, which follows its stop of the streams */
      if (run->hold_manifest && gst_message_parse_context_type (message, &type)
          && !strcmp (type, "webkit.resource-loader")) {
        GstPad *pad = gst_element_get_static_pad (GST_ELEMENT (GST_MESSAGE_SRC (message)), "sink");

        run->hold_manifest = FALSE;
        g_mutex_lock (&run->lock);
        run->manifest_held = 1;
        g_cond_broadcast (&run->cond);
        g_mutex_unlock (&run->lock);
        while (!GST_PAD_IS_FLUSHING (pad))
          g_usleep (1000);
        gst_object_unref (pad);
      }
      if (run->supply_mapper && gst_message_parse_context_type (message, &type)
          && !strcmp (type, "webkit.resource-loader")) {
        GstContext *context = gst_context_new ("webkit.resource-loader", FALSE);
        gst_structure_set (gst_context_writable_structure (context), "uri-mapper", G_TYPE_POINTER,
            map_uri, NULL);
        gst_element_set_context (GST_ELEMENT (GST_MESSAGE_SRC (message)), context);
        gst_context_unref (context);
      }
      break;
    case GST_MESSAGE_ERROR:
    case GST_MESSAGE_WARNING:{
      GError *error = NULL;
      gchar *debug = NULL;
      gboolean is_error = GST_MESSAGE_TYPE (message) == GST_MESSAGE_ERROR;

      if (is_error)
        gst_message_parse_error (message, &error, &debug);
      else
        gst_message_parse_warning (message, &error, &debug);
      g_mutex_lock (&run->lock);
      if (is_error) {
        if (!run->errors++)
          run->error_text = g_strdup_printf ("%s (%s)", error->message, debug ? debug : "");
      } else if (debug && strstr (debug, "Ending text stream")) {
        run->text_ended++;
      }
      g_cond_broadcast (&run->cond);
      g_mutex_unlock (&run->lock);
      g_clear_error (&error);
      g_free (debug);
      break;
    }
    case GST_MESSAGE_EOS:
    case GST_MESSAGE_ASYNC_DONE:
      g_mutex_lock (&run->lock);
      if (GST_MESSAGE_TYPE (message) == GST_MESSAGE_EOS)
        run->eos++;
      else
        run->async_done++;
      g_cond_broadcast (&run->cond);
      g_mutex_unlock (&run->lock);
      break;
    default:
      break;
  }
  return GST_BUS_PASS;
}

/* The download helper reports a refused URI in its debug log only */
static void on_log (GstDebugCategory * category, GstDebugLevel level, const gchar * file,
    const gchar * function, gint line, GObject * object, GstDebugMessage * message, gpointer user_data)
{
  Run *run = user_data;

  if (level != GST_LEVEL_ERROR
      || !strstr (gst_debug_message_get (message), "Refusing to download URI with disallowed scheme"))
    return;
  g_mutex_lock (&run->lock);
  run->refusals++;
  g_cond_broadcast (&run->cond);
  g_mutex_unlock (&run->lock);
}

/* Waits for @counter to leave @from; an error, the end of the stream or 30 s end the wait */
static gboolean wait_for (Run * run, gint * counter, gint from)
{
  gint64 end = g_get_monotonic_time () + 30 * G_TIME_SPAN_SECOND;
  gboolean ok = TRUE;

  g_mutex_lock (&run->lock);
  while (*counter == from && !run->errors && (counter == &run->eos || !run->eos) && ok)
    ok = g_cond_wait_until (&run->cond, &run->lock, end);
  ok = *counter != from;
  g_mutex_unlock (&run->lock);
  return ok;
}

/* Each decoded stream ends in a fakesink. A text stream has no data to preroll with */
static void on_pad_added (GstElement * decoder, GstPad * pad, GstElement * pipeline)
{
  GstElement *sink = gst_element_factory_make ("fakesink", NULL);
  GstPad *sinkpad = gst_element_get_static_pad (sink, "sink");

  if (g_str_has_prefix (GST_PAD_NAME (pad), "text"))
    g_object_set (sink, "async", FALSE, NULL);
  gst_bin_add (GST_BIN (pipeline), sink);
  gst_pad_link (pad, sinkpad);
  gst_object_unref (sinkpad);
  gst_element_sync_state_with_parent (sink);
}

static void on_watchdog (int signal)
{
  static const char text[] = "FAIL teardown-manifest: the state change to NULL did not return\n";

  if (write (2, text, sizeof text - 1) < 0) {
  }
  _exit (1);
}

#define FAIL(...) do { g_printerr ("FAIL %s: ", name); g_printerr (__VA_ARGS__); g_printerr ("\n"); return 1; } while (0)

int main (int argc, char **argv)
{
  const gchar *name = argc > 1 ? argv[1] : "";
  Run run = { 0 };
  GstElement *playbin, *decoder;
  GstBus *bus;
  gchar *uri;
  const gchar *expect_error = NULL;
  gboolean expect_refusal = FALSE;

  gst_init (&argc, &argv);
  rig_root = g_getenv ("RIG_ROOT");
  if (!rig_root || argc < 2)
    FAIL ("usage: RIG_ROOT=dir main <case>");
  gst_element_register (NULL, "rigsrc", GST_RANK_PRIMARY + 100, rig_src_get_type ());
  g_mutex_init (&run.lock);
  g_cond_init (&run.cond);
  gst_debug_add_log_function (on_log, &run, NULL);
  if (!g_getenv ("GST_DEBUG")) {
    gst_debug_remove_log_function (gst_debug_log_default);
    gst_debug_set_threshold_for_name ("adaptivedemux2", GST_LEVEL_ERROR);
  }

  if (!strcmp (name, "mapped")) {
    run.supply_mapper = TRUE;
    uri = g_strdup ("rig://media.test/master-app.m3u8");
  } else if (!strcmp (name, "local")) {
    uri = g_strdup_printf ("file://%s/master-file.m3u8", rig_root);
  } else if (!strcmp (name, "remote-file")) {
    uri = g_strdup ("http://media.test/master-file.m3u8");
    expect_refusal = TRUE;
  } else if (!strcmp (name, "manifest-scheme")) {
    uri = g_strdup ("rig://media.test/master-app.m3u8");
    expect_error = "Invalid manifest URI";
  } else if (!strcmp (name, "empty-playlist")) {
    run.supply_mapper = TRUE;
    uri = g_strdup ("rig://media.test/master-empty.m3u8");
    expect_error = "Could not update any variant playlist";
  } else if (!strcmp (name, "subtitle-seek")) {
    run.supply_mapper = TRUE;
    uri = g_strdup ("rig://media.test/master-subs.m3u8");
  } else if (!strcmp (name, "teardown-manifest")) {
    run.supply_mapper = run.hold_manifest = TRUE;
    uri = g_strdup ("rig://media.test/master-held.m3u8");
  } else
    FAIL ("unknown case");

  playbin = gst_pipeline_new (NULL);
  decoder = gst_element_factory_make ("uridecodebin3", NULL);
  if (!decoder)
    FAIL ("no uridecodebin3");
  g_object_set (decoder, "uri", uri, NULL);
  g_signal_connect (decoder, "pad-added", G_CALLBACK (on_pad_added), playbin);
  gst_bin_add (GST_BIN (playbin), decoder);
  bus = gst_element_get_bus (playbin);
  gst_bus_set_sync_handler (bus, on_sync_message, &run, NULL);

  if (!strcmp (name, "subtitle-seek")) {
    gint64 end;

    gst_element_set_state (playbin, GST_STATE_PAUSED);
    if (!wait_for (&run, &run.async_done, 0))
      FAIL ("no preroll: %s", run.error_text ? run.error_text : "timeout");
    /* The subtitle playlist is loading: its source waits at the gate */
    end = g_get_monotonic_time () + 30 * G_TIME_SPAN_SECOND;
    g_mutex_lock (&gate_lock);
    while (gate_waiters == 0 && g_get_monotonic_time () < end) {
      g_mutex_unlock (&gate_lock);
      g_usleep (10000);
      g_mutex_lock (&gate_lock);
    }
    g_mutex_unlock (&gate_lock);
    if (g_atomic_int_get (&gate_waiters) == 0)
      FAIL ("the subtitle playlist was not requested");
    if (!gst_element_seek_simple (playbin, GST_FORMAT_TIME, GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE,
            5 * GST_SECOND))
      FAIL ("the seek failed while the subtitle playlist was loading");
    if (!wait_for (&run, &run.async_done, 1))
      FAIL ("no preroll after the seek: %s", run.error_text ? run.error_text : "timeout");
    /* The subtitle playlist fails: its file does not exist */
    g_mutex_lock (&gate_lock);
    gate_open = TRUE;
    g_cond_broadcast (&gate_cond);
    g_mutex_unlock (&gate_lock);
    if (!wait_for (&run, &run.text_ended, 0))
      FAIL ("no warning for the failed subtitle playlist: %s", run.error_text ? run.error_text : "timeout");
    if (!gst_element_seek_simple (playbin, GST_FORMAT_TIME, GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE,
            10 * GST_SECOND))
      FAIL ("the seek failed after the subtitle stream ended");
  }

  gst_element_set_state (playbin, GST_STATE_PLAYING);
  if (!strcmp (name, "teardown-manifest")) {
    /* The variant playlist never loads: the demuxer would wait for it */
    if (!wait_for (&run, &run.manifest_held, 0))
      FAIL ("the demuxer did not start on its manifest: %s", run.error_text ? run.error_text : "timeout");
    signal (SIGALRM, on_watchdog);
    alarm (20);
    gst_element_set_state (playbin, GST_STATE_NULL);
    alarm (0);
    g_print ("PASS %s\n", name);
  } else if (expect_refusal) {
    if (!wait_for (&run, &run.refusals, 0))
      FAIL ("expected the file: download to be refused, got %s",
          run.eos ? "EOS" : run.error_text ? run.error_text : "a timeout");
    g_print ("PASS %s: the file: URI of an http: manifest was refused\n", name);
  } else if (expect_error) {
    if (!wait_for (&run, &run.errors, 0))
      FAIL ("expected an error, got %s", run.eos ? "EOS" : "a timeout");
    if (!strstr (run.error_text, expect_error))
      FAIL ("expected \"%s\", got %s", expect_error, run.error_text);
    g_print ("PASS %s: %s\n", name, expect_error);
  } else {
    if (!wait_for (&run, &run.eos, 0))
      FAIL ("expected EOS, got %s", run.error_text ? run.error_text : "a timeout");
    if (run.supply_mapper && g_atomic_int_get (&mapper_calls) == 0)
      FAIL ("the uri-mapper was not used");
    g_print ("PASS %s\n", name);
  }
  /* Blocked sources leave with the pipeline */
  g_mutex_lock (&gate_lock);
  gate_open = TRUE;
  g_cond_broadcast (&gate_cond);
  g_mutex_unlock (&gate_lock);
  gst_element_set_state (playbin, GST_STATE_NULL);
  gst_object_unref (bus);
  gst_object_unref (playbin);
  g_free (uri);
  return 0;
}
