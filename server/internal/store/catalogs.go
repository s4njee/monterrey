package store

import (
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
)

// Catalog is another server's OPDS catalog (backlog B13.9). Its URL, Secret and Seal stay
// on this server.
type Catalog struct {
	ID, Name, URL    string
	Username, SignIn string
	Secret, Search   string
	Shared           bool
	Seal             []byte
	AddedAt          int64
}

const catalogColumns = `id, name, url, username, sign_in, secret, search, shared, seal, added_at`

func scanCatalog(row interface{ Scan(...any) error }) (*Catalog, error) {
	c := &Catalog{}
	err := row.Scan(&c.ID, &c.Name, &c.URL, &c.Username, &c.SignIn, &c.Secret, &c.Search, &c.Shared, &c.Seal, &c.AddedAt)
	return c, err
}

// Catalogs lists the catalogs in the order they were added.
func (s *Store) Catalogs(ctx context.Context) ([]*Catalog, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT `+catalogColumns+` FROM catalogs ORDER BY added_at, name`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*Catalog
	for rows.Next() {
		c, err := scanCatalog(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

func (s *Store) Catalog(ctx context.Context, id string) (*Catalog, error) {
	c, err := scanCatalog(s.DB.QueryRowContext(ctx, `SELECT `+catalogColumns+` FROM catalogs WHERE id = ?`, id))
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return c, err
}

// NewSeal is the key for a catalog's links. A new one makes the links given out before
// useless.
func NewSeal() []byte {
	seal := make([]byte, 32)
	_, _ = rand.Read(seal)
	return seal
}

// AddCatalog saves a new catalog and gives it its ID.
func (s *Store) AddCatalog(ctx context.Context, c *Catalog) error {
	c.ID, c.Seal, c.AddedAt = randomID(), NewSeal(), s.now().UnixMilli()
	_, err := s.DB.ExecContext(ctx, `INSERT INTO catalogs (`+catalogColumns+`) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		c.ID, c.Name, c.URL, c.Username, c.SignIn, c.Secret, c.Search, c.Shared, c.Seal, c.AddedAt)
	return err
}

func (s *Store) SaveCatalog(ctx context.Context, c *Catalog) error {
	return changedOne(s.DB.ExecContext(ctx, `UPDATE catalogs SET name = ?, url = ?, username = ?, sign_in = ?, secret = ?, search = ?, shared = ?, seal = ? WHERE id = ?`,
		c.Name, c.URL, c.Username, c.SignIn, c.Secret, c.Search, c.Shared, c.Seal, c.ID))
}

// SetCatalogSecret keeps a token that replaced another, unless the sign-in has changed
// in the meantime.
func (s *Store) SetCatalogSecret(ctx context.Context, id, old, secret string) error {
	_, err := s.DB.ExecContext(ctx, `UPDATE catalogs SET secret = ? WHERE id = ? AND secret = ?`, secret, id, old)
	return err
}

func (s *Store) RemoveCatalog(ctx context.Context, id string) error {
	return changedOne(s.DB.ExecContext(ctx, `DELETE FROM catalogs WHERE id = ?`, id))
}

func changedOne(res sql.Result, err error) error {
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}
