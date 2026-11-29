CREATE TABLE local_permit_blobs (
    league_id TEXT NOT NULL REFERENCES local_leagues(id),
    sha256 TEXT NOT NULL CHECK(length(sha256)=64),
    bytes BLOB NOT NULL CHECK(length(bytes) BETWEEN 1 AND 10485760),
    PRIMARY KEY(league_id,sha256)
);
CREATE TABLE local_permits (
    id TEXT PRIMARY KEY,
    league_id TEXT NOT NULL REFERENCES local_leagues(id),
    data TEXT NOT NULL,
    file TEXT,
    sha256 TEXT,
    CHECK ((file IS NULL)=(sha256 IS NULL)),
    FOREIGN KEY(league_id,sha256) REFERENCES local_permit_blobs(league_id,sha256),
    UNIQUE(league_id,id)
);
CREATE TABLE local_permit_locations (
    league_id TEXT NOT NULL,
    permit_id TEXT NOT NULL,
    location_id TEXT NOT NULL,
    PRIMARY KEY(permit_id,location_id),
    FOREIGN KEY(league_id,permit_id) REFERENCES local_permits(league_id,id),
    FOREIGN KEY(league_id,location_id) REFERENCES local_locations(league_id,id)
);
CREATE TABLE local_permit_fields (
    league_id TEXT NOT NULL,
    permit_id TEXT NOT NULL,
    field_id TEXT NOT NULL,
    PRIMARY KEY(permit_id,field_id),
    FOREIGN KEY(league_id,permit_id) REFERENCES local_permits(league_id,id),
    FOREIGN KEY(league_id,field_id) REFERENCES local_fields(league_id,id)
);
INSERT INTO local_permit_migrations(version) VALUES(1);
