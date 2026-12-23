package httpapi

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"

	"monterrey/server/internal/auth"
	"monterrey/server/internal/library"
	"monterrey/server/internal/store"
)

func pathID(w http.ResponseWriter, r *http.Request) (int64, bool) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		writeError(w, http.StatusBadRequest, "bad id")
		return 0, false
	}
	return id, true
}

func (a *api) adminUsers(w http.ResponseWriter, r *http.Request) {
	us, err := a.Store.Users(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, us)
}

// accessRequest is what an admin sends to set what a reader may do and see. Fields left
// out stay as they are.
type accessRequest struct {
	LibraryIDs  *[]int64        `json:"libraryIds"` // [] = all libraries
	CanDownload *bool           `json:"canDownload"`
	CanUpload   *bool           `json:"canUpload"`
	CanEdit     *bool           `json:"canEdit"`
	MaxAge      json.RawMessage `json:"maxAge"` // null = no limit
	HideUnrated *bool           `json:"hideUnrated"`
}

// apply changes access as asked, or answers 400.
func (a *api) apply(w http.ResponseWriter, r *http.Request, req accessRequest, access *store.Access) bool {
	if req.LibraryIDs != nil {
		if !a.knownLibraries(w, r, *req.LibraryIDs) {
			return false
		}
		access.LibraryIDs = append([]int64{}, *req.LibraryIDs...)
	}
	for _, f := range []struct {
		to   *bool
		from *bool
	}{{&access.CanDownload, req.CanDownload}, {&access.CanUpload, req.CanUpload}, {&access.CanEdit, req.CanEdit}, {&access.HideUnrated, req.HideUnrated}} {
		if f.from != nil {
			*f.to = *f.from
		}
	}
	if req.MaxAge != nil {
		var age *int
		if err := json.Unmarshal(req.MaxAge, &age); err != nil || age != nil && (*age < 0 || *age > 21) {
			writeError(w, http.StatusBadRequest, "maxAge must be an age from 0 to 21, or null for no limit")
			return false
		}
		access.MaxAge = age
	}
	return true
}

func (a *api) adminCreateUser(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
		IsAdmin  bool   `json:"isAdmin"`
		accessRequest
	}
	if !readJSON(w, r, &req) {
		return
	}
	if err := auth.ValidateCredentials(req.Username, req.Password); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	access := store.ReaderAccess()
	if !a.apply(w, r, req.accessRequest, &access) {
		return
	}
	hash, err := auth.HashPassword(req.Password)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	u, err := a.Store.CreateUserWith(r.Context(), req.Username, hash, req.IsAdmin, access)
	if errors.Is(err, store.ErrConflict) {
		writeError(w, http.StatusConflict, "username is taken")
		return
	}
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, u)
}

// knownLibraries answers 400 unless every id names a configured library.
func (a *api) knownLibraries(w http.ResponseWriter, r *http.Request, ids []int64) bool {
	if len(ids) == 0 {
		return true
	}
	libs, err := a.Store.Libraries(r.Context(), 0)
	if err != nil {
		a.internal(w, r, err)
		return false
	}
	known := map[int64]bool{}
	for _, lib := range libs {
		known[lib.ID] = true
	}
	for _, id := range ids {
		if !known[id] {
			writeError(w, http.StatusBadRequest, fmt.Sprintf("no library with id %d", id))
			return false
		}
	}
	return true
}

// lastAdminGuard stops changes that would leave no enabled admin.
func (a *api) lastAdminGuard(w http.ResponseWriter, r *http.Request, target *store.User, staysAdmin bool) bool {
	if !target.IsAdmin || target.Disabled || staysAdmin {
		return true
	}
	n, err := a.Store.AdminCount(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return false
	}
	if n <= 1 {
		writeError(w, http.StatusConflict, "this is the last admin; make someone else an admin first")
		return false
	}
	return true
}

func (a *api) adminUpdateUser(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	target, err := a.Store.User(r.Context(), id)
	if err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	var req struct {
		IsAdmin  *bool `json:"isAdmin"`
		Disabled *bool `json:"disabled"`
		// TwoFactor can only be turned off here, for someone who lost their phone.
		TwoFactor *bool `json:"twoFactor"`
		accessRequest
	}
	if !readJSON(w, r, &req) {
		return
	}
	if req.TwoFactor != nil && *req.TwoFactor {
		writeError(w, http.StatusBadRequest, "readers turn on two-factor sign-in themselves, under Account")
		return
	}
	isAdmin, disabled := target.IsAdmin, target.Disabled
	if req.IsAdmin != nil {
		isAdmin = *req.IsAdmin
	}
	if req.Disabled != nil {
		disabled = *req.Disabled
	}
	if !a.lastAdminGuard(w, r, target, isAdmin && !disabled) {
		return
	}
	access := target.Access
	if target.IsAdmin && !isAdmin { // back to what readers get, not an admin's everything
		access = store.ReaderAccess()
		access.LibraryIDs = target.LibraryIDs
	}
	if !a.apply(w, r, req.accessRequest, &access) {
		return
	}
	if err := a.Store.UpdateUser(r.Context(), id, isAdmin, disabled, access); err != nil {
		a.internal(w, r, err)
		return
	}
	if req.TwoFactor != nil && target.TwoFactor {
		if err := a.Store.SetSecondFactor(r.Context(), id, "", 0, nil); err != nil {
			a.internal(w, r, err)
			return
		}
		a.log.Info("two-factor sign-in turned off by an admin", "username", target.Username, "admin", currentUser(r).Username)
	}
	u, _ := a.Store.User(r.Context(), id)
	writeJSON(w, http.StatusOK, u)
}

func (a *api) adminDeleteUser(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	target, err := a.Store.User(r.Context(), id)
	if err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	if !a.lastAdminGuard(w, r, target, false) {
		return
	}
	if err := a.Store.DeleteUser(r.Context(), id); err != nil {
		a.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (a *api) adminSetPassword(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(w, r)
	if !ok {
		return
	}
	var req struct {
		Password string `json:"password"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	target, err := a.Store.User(r.Context(), id)
	if err != nil {
		if !notFound(w, err) {
			a.internal(w, r, err)
		}
		return
	}
	if err := auth.ValidateCredentials(target.Username, req.Password); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	hash, err := auth.HashPassword(req.Password)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if err := a.Store.SetPassword(r.Context(), id, hash); err != nil {
		a.internal(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (a *api) adminLibraries(w http.ResponseWriter, r *http.Request) {
	libs, err := a.Store.Libraries(r.Context(), 0)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	type adminLibrary struct {
		store.Library
		Writable bool `json:"writable,omitempty"`
		// Scan is the running scan's progress, if one is running.
		Scan *library.Progress `json:"scan,omitempty"`
	}
	var upload library.Root
	if a.Scanner != nil {
		upload, _ = a.Scanner.UploadRoot()
	}
	out := make([]adminLibrary, 0, len(libs))
	for _, lib := range libs {
		l := adminLibrary{Library: lib, Writable: upload.Writable && upload.ID == lib.ID}
		if a.Scanner != nil {
			if p, ok := a.Scanner.Progress(lib.ID); ok {
				l.Scan = &p
			}
		}
		out = append(out, l)
	}
	writeJSON(w, http.StatusOK, out)
}

// adminUndated lists a library's comics that have no cover date (backlog-comics C2.2).
func (a *api) adminUndated(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || !a.knownLibraries(w, r, []int64{id}) {
		if err != nil {
			writeError(w, http.StatusNotFound, "no such library")
		}
		return
	}
	comics, err := a.Store.UndatedComics(r.Context(), id, 1000)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": comics})
}

const maxUploadBytes = 512 << 20

// roomForUpload checks that uploads are on and there is room for one.
func (a *api) roomForUpload(w http.ResponseWriter, r *http.Request) bool {
	if a.Scanner == nil {
		writeError(w, http.StatusNotFound, library.ErrUploadsDisabled.Error())
		return false
	}
	if r.ContentLength > maxUploadBytes {
		writeError(w, http.StatusRequestEntityTooLarge, "files must be 512 MiB or smaller")
		return false
	}
	if root, ok := a.Scanner.UploadRoot(); ok {
		if free, low := a.lowOnSpace(root.Path, max(r.ContentLength, 0)); low {
			writeError(w, http.StatusInsufficientStorage, fmt.Sprintf(
				"the server is short of disk space (%s free, and %s is kept free); free some space or lower MONTERREY_MIN_FREE",
				humanBytes(int64(free)), humanBytes(a.MinFree)))
			return false
		}
	}
	return true
}

func (a *api) adminUpload(w http.ResponseWriter, r *http.Request) {
	if !a.seesUploads(w, r) || !a.roomForUpload(w, r) {
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxUploadBytes)
	defer r.Body.Close()
	id, err := a.Scanner.Import(r.Context(), r.URL.Query().Get("filename"), r.Body)
	if a.uploadErrors(w, r, err) {
		return
	}
	w.Header().Set("Location", "/api/books/"+id)
	writeJSON(w, http.StatusCreated, map[string]string{"id": id})
}

// adminScan starts a rescan in the background ("Rescan now").
func (a *api) adminScan(w http.ResponseWriter, r *http.Request) {
	var req struct {
		LibraryID int64 `json:"libraryId"` // 0 = all
	}
	if r.ContentLength != 0 && !readJSON(w, r, &req) {
		return
	}
	var roots []library.Root
	for _, root := range a.Scanner.Roots() {
		if req.LibraryID == 0 || root.ID == req.LibraryID {
			roots = append(roots, root)
		}
	}
	if len(roots) == 0 {
		writeError(w, http.StatusNotFound, "no such library")
		return
	}
	go func() {
		for _, root := range roots {
			if _, err := a.Scanner.Scan(a.Background, root.ID); err != nil {
				a.log.Error("manual scan failed", "library", root.Name, "err", err)
			}
		}
	}()
	writeJSON(w, http.StatusAccepted, map[string]any{"started": len(roots)})
}

func (a *api) adminErrors(w http.ResponseWriter, r *http.Request) {
	errs, err := a.Store.ScanErrors(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, errs)
}
