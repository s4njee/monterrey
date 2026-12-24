package httpapi

import (
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"monterrey/server/internal/library"
)

// Uploads in parts (backlog B11.1). A client starts an upload, sends its parts in
// order, each naming the offset it starts at, and asks for it to be finished. After a
// dropped connection it asks how much arrived and goes on from there.

// finishWait is how long a client waits for a book to be added before it is told to
// ask again: reading a large file can outlast a reverse proxy.
const finishWait = 20 * time.Second

// uploadFinishes are the uploads being added to the library, and how they went, for
// clients whose first answer didn't arrive.
type uploadFinishes struct {
	mu  sync.Mutex
	all map[string]*uploadFinish
}

type uploadFinish struct {
	done chan struct{}
	book string
	err  error
}

// uploadsOn answers 404 when the server takes no uploads. A copy of Kavita's database
// (B11.7) needs no uploads folder.
func (a *api) uploadsOn(w http.ResponseWriter, r *http.Request) bool {
	if a.Scanner != nil {
		if a.Scanner.IsDatabaseUpload(r.PathValue("id")) {
			return true
		}
		if _, ok := a.Scanner.UploadRoot(); ok {
			return true
		}
	}
	writeError(w, http.StatusNotFound, library.ErrUploadsDisabled.Error())
	return false
}

// seesUploads checks that a reader who may add books would see them: that the uploads
// library is among theirs.
func (a *api) seesUploads(w http.ResponseWriter, r *http.Request) bool {
	if a.uploadsVisible(r) {
		return true
	}
	writeError(w, http.StatusForbidden, "your account can't see the library uploads go to; ask an admin")
	return false
}

func (a *api) uploadsVisible(r *http.Request) bool {
	if a.Scanner == nil {
		return true
	}
	root, ok := a.Scanner.UploadRoot()
	libraries := currentUser(r).LibraryIDs
	return !ok || len(libraries) == 0 || slices.Contains(libraries, root.ID)
}

// roomFor checks there is disk space for this many more bytes of uploads.
func (a *api) roomFor(w http.ResponseWriter, bytes int64) bool {
	dir := a.DataDir
	if root, ok := a.Scanner.UploadRoot(); ok {
		dir = root.Path
	}
	free, low := a.lowOnSpace(dir, bytes)
	if low {
		writeError(w, http.StatusInsufficientStorage, fmt.Sprintf(
			"the server is short of disk space (%s free, and %s is kept free); free some space or lower MONTERREY_MIN_FREE",
			humanBytes(int64(free)), humanBytes(a.MinFree)))
	}
	return !low
}

func writeUploadState(w http.ResponseWriter, status int, u library.Upload) {
	writeJSON(w, status, struct {
		library.Upload
		PartSize int64 `json:"partSize"`
	}{u, library.PartBytes})
}

// adminUploads lists the uploads this admin started and hasn't finished.
func (a *api) adminUploads(w http.ResponseWriter, r *http.Request) {
	if !a.uploadsOn(w, r) {
		return
	}
	list, err := a.Scanner.Uploads(currentUser(r).ID)
	if a.uploadErrors(w, r, err) {
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": list, "partSize": library.PartBytes})
}

func (a *api) adminStartUpload(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Filename string `json:"filename"`
		Size     int64  `json:"size"`
		Key      string `json:"key"`
		Replaces string `json:"replaces"`
	}
	if a.Scanner == nil || !readJSON(w, r, &req) {
		return
	}
	database := strings.HasSuffix(strings.ToLower(req.Filename), ".db")
	if (database || req.Replaces != "") && !currentUser(r).IsAdmin {
		writeError(w, http.StatusForbidden, "only an admin can do that")
		return
	}
	if !database && (!a.uploadsOn(w, r) || !a.seesUploads(w, r)) {
		return
	}
	if len(req.Key) > 500 {
		writeError(w, http.StatusBadRequest, "the key is too long")
		return
	}
	if req.Replaces != "" {
		b, err := a.Store.Book(r.Context(), req.Replaces)
		if a.uploadErrors(w, r, err) {
			return
		}
		if root, _ := a.Scanner.UploadRoot(); b.LibraryID != root.ID {
			a.uploadErrors(w, r, library.ErrNotUploaded)
			return
		}
	}
	if !a.roomFor(w, min(max(req.Size, 0), library.MaxUploadBytes)) {
		return
	}
	start := a.Scanner.StartUpload
	if database {
		start = a.Scanner.StartDatabaseUpload
	}
	u, err := start(library.Upload{
		UserID: currentUser(r).ID, Filename: req.Filename, Size: req.Size, Key: req.Key, Replaces: req.Replaces,
	})
	if a.uploadErrors(w, r, err) {
		return
	}
	writeUploadState(w, http.StatusOK, u)
}

func (a *api) adminUploadStatus(w http.ResponseWriter, r *http.Request) {
	if !a.uploadsOn(w, r) {
		return
	}
	u, err := a.Scanner.UploadState(currentUser(r).ID, r.PathValue("id"))
	if a.uploadErrors(w, r, err) {
		return
	}
	writeUploadState(w, http.StatusOK, u)
}

// adminUploadPart takes one part. A part that starts elsewhere than the file ends gets
// 409 with how much has arrived.
func (a *api) adminUploadPart(w http.ResponseWriter, r *http.Request) {
	if !a.uploadsOn(w, r) {
		return
	}
	offset, err := strconv.ParseInt(r.Header.Get("Upload-Offset"), 10, 64)
	if err != nil || offset < 0 {
		writeError(w, http.StatusBadRequest, "name where the part starts in Upload-Offset")
		return
	}
	if r.ContentLength > library.MaxPartBytes {
		writeError(w, http.StatusRequestEntityTooLarge, "a part must be "+humanBytes(library.MaxPartBytes)+" or smaller")
		return
	}
	if !a.roomFor(w, max(r.ContentLength, 0)) {
		return
	}
	rc := http.NewResponseController(w)
	body := http.MaxBytesReader(w, r.Body, library.MaxPartBytes)
	u, err := a.Scanner.WritePart(currentUser(r).ID, r.PathValue("id"), offset, body, func() {
		_ = rc.SetReadDeadline(time.Now())
	})
	var at *library.OffsetError
	if errors.As(err, &at) {
		writeJSON(w, http.StatusConflict, map[string]any{"error": err.Error(), "received": at.Received})
		return
	}
	if err != nil && r.Context().Err() != nil {
		return // the sender is gone; what arrived is kept
	}
	if a.uploadErrors(w, r, err) {
		return
	}
	writeUploadState(w, http.StatusOK, u)
}

func (a *api) adminCancelUpload(w http.ResponseWriter, r *http.Request) {
	if !a.uploadsOn(w, r) || a.uploadErrors(w, r, a.Scanner.CancelUpload(currentUser(r).ID, r.PathValue("id"))) {
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// adminFinishUpload checks the whole file and adds it to the library. It answers 202
// while that is still going on; the client asks again.
func (a *api) adminFinishUpload(w http.ResponseWriter, r *http.Request) {
	if !a.uploadsOn(w, r) {
		return
	}
	id, user := r.PathValue("id"), currentUser(r).ID
	key := strconv.FormatInt(user, 10) + "/" + id
	a.finishes.mu.Lock()
	f := a.finishes.all[key]
	if f == nil {
		f = &uploadFinish{done: make(chan struct{})}
		if a.finishes.all == nil {
			a.finishes.all = map[string]*uploadFinish{}
		}
		a.finishes.all[key] = f
		go func() {
			f.book, f.err = a.Scanner.FinishUpload(a.Background, user, id)
			close(f.done)
			// Remembered for a while, for a client that lost the answer.
			time.AfterFunc(10*time.Minute, func() { a.finishes.forget(key, f) })
		}()
	}
	a.finishes.mu.Unlock()

	select {
	case <-f.done:
	case <-time.After(finishWait):
		writeJSON(w, http.StatusAccepted, map[string]bool{"adding": true})
		return
	case <-r.Context().Done():
		return
	}
	if a.uploadErrors(w, r, f.err) {
		if !library.UploadRefused(f.err) {
			a.finishes.forget(key, f) // worth another try
		}
		return
	}
	w.Header().Set("Location", "/api/books/"+f.book)
	writeJSON(w, http.StatusCreated, map[string]string{"id": f.book})
}

func (u *uploadFinishes) forget(key string, f *uploadFinish) {
	u.mu.Lock()
	defer u.mu.Unlock()
	if u.all[key] == f {
		delete(u.all, key)
	}
}
