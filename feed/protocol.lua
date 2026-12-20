-- OPDS link relations shared by the feed mappers.
local Protocol = {
	CATALOG_TYPE = "application/atom%+xml",
	ACQUISITION_REL = "^http://opds%-spec%.org/acquisition",
	BORROW_REL = "http://opds-spec.org/acquisition/borrow",
	CATALOG_REL = {
		subsection = true, ["http://opds-spec.org/subsection"] = true, ["http://opds-spec.org/crawlable"] = true,
		["http://opds-spec.org/sort/popular"] = true, ["http://opds-spec.org/sort/new"] = true,
	},
	IMAGE_REL = {
		["http://opds-spec.org/image"] = true, ["http://opds-spec.org/cover"] = true, ["x-stanza-cover-image"] = true,
	},
	THUMBNAIL_REL = {
		["http://opds-spec.org/image/thumbnail"] = true, ["http://opds-spec.org/thumbnail"] = true,
		["x-stanza-cover-image-thumbnail"] = true,
	},
}

return Protocol
