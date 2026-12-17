-- Cover loading, rendering and neighbor prefetch for OPDS menus.
local RenderImage = require("ui/renderimage")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local logger = require("logger")
local Covers = require("covers")
local INPUT_QUIET_TIME = 0.25
local CoverLoader = {}

function CoverLoader.getMemory(menu)
	if not menu._cover_memory then menu._cover_memory = Covers.Memory:new() end
	return menu._cover_memory
end

function CoverLoader.pinWidget(memory, widget)
	local ImageWidget = require("ui/widget/imagewidget")
	local release = memory:pin(widget.image)
	function widget:free()
		ImageWidget.free(self)
		self.image = nil
		release()
	end
	return widget
end

local function extractUniqueUrls(items_to_update)
	local urls, items_by_url = {}, {}
	for _, item_data in ipairs(items_to_update) do
		local url = item_data.entry.cover_url
		if url then
			local list = items_by_url[url] or {}
			items_by_url[url] = list
			if #list == 0 then urls[#urls + 1] = url end
			list[#list + 1] = item_data
		end
	end
	return urls, items_by_url
end

local function prefetchEnabled(menu)
	local s = menu.settings
	return s and s.cover_prefetch_enabled == true and s.cover_cache_enabled ~= false and s.cover_parallel_downloads ~= false
end

function CoverLoader.defer(menu)
	menu._cover_pause_until = time.now() + time.s(INPUT_QUIET_TIME)
	if menu._cover_batch then menu._cover_batch:defer() end
	if menu._cover_prefetch_batch then menu._cover_prefetch_batch:defer() end
	if UIManager:getTopmostVisibleWidget() == menu then CoverLoader.schedulePrefetch(menu) end
end

function CoverLoader.stopPrefetch(menu)
	if menu._scheduled_cover_prefetch then UIManager:unschedule(menu._scheduled_cover_prefetch) end
	if menu._halt_cover_prefetch then menu._halt_cover_prefetch() end
	menu._scheduled_cover_prefetch, menu._halt_cover_prefetch, menu._cover_prefetch_batch = nil, nil, nil
end

function CoverLoader.schedulePrefetch(menu)
	if not menu._last_mode_had_covers then
		menu._cover_prefetch_context = nil
		return
	end
	local previous = menu._cover_prefetch_context
	local same = previous and previous.items == menu.item_table and previous.perpage == menu.perpage
		and previous.mode == menu._last_display_mode
	local direction = 1
	if same then
		direction = menu.page == previous.page and previous.direction or (menu.page > previous.page and 1 or -1)
	end
	menu._cover_prefetch_context = { items = menu.item_table, page = menu.page, perpage = menu.perpage,
		mode = menu._last_display_mode, direction = direction }
	if not prefetchEnabled(menu) or menu._scheduled_cover_prefetch
		or (menu._cover_prefetch_batch and not menu._cover_prefetch_batch.cancelled) then return end
	local neighbor = menu.page + direction
	if neighbor < 1 or neighbor > math.ceil(#menu.item_table / menu.perpage) then return end
	local items = {}
	for index = (neighbor - 1) * menu.perpage + 1, math.min(neighbor * menu.perpage, #menu.item_table) do
		items[#items + 1] = { entry = menu.item_table[index] }
	end
	local urls = extractUniqueUrls(items)
	if #urls == 0 then return end
	local generation = menu._cover_generation
	local function can_continue()
		return menu._cover_generation == generation and prefetchEnabled(menu) and UIManager:getTopmostVisibleWidget() == menu
	end
	local function start_when_idle()
		menu._scheduled_cover_prefetch = nil
		if not can_continue() then return end
		local pending = menu._items_to_update and #menu._items_to_update > 0
		if pending or (menu._cover_batch and menu._cover_batch.loading) or time.now() < (menu._cover_pause_until or 0) then
			menu._scheduled_cover_prefetch = start_when_idle
			UIManager:scheduleIn(INPUT_QUIET_TIME, start_when_idle)
			return
		end
		local settings = menu.settings
		menu._cover_prefetch_batch, menu._halt_cover_prefetch = Covers.prefetch(urls, menu.root_catalog_username,
			menu.root_catalog_password, settings.cover_cache_max_mb, settings.cover_cache_ttl_minutes, can_continue, menu.root_catalog_url or false)
	end
	menu._scheduled_cover_prefetch = start_when_idle
	UIManager:scheduleIn(INPUT_QUIET_TIME, start_when_idle)
end

function CoverLoader.stopLoading(menu)
	CoverLoader.stopPrefetch(menu)
	menu._cover_generation = (menu._cover_generation or 0) + 1
	if menu._scheduled_cover_load then UIManager:unschedule(menu._scheduled_cover_load) end
	menu._scheduled_cover_load = nil
	if menu.halt_image_loading then menu.halt_image_loading() end
	menu.halt_image_loading, menu._cover_batch = nil, nil
end

function CoverLoader.loadVisibleCovers(menu)
	if not menu._items_to_update or #menu._items_to_update == 0 then return nil end
	local urls, items_by_url = extractUniqueUrls(menu._items_to_update)
	if #urls == 0 then return nil end
	local s = menu.settings
	local cache_enabled = not s or s.cover_cache_enabled ~= false
	local max_mb = s and s.cover_cache_enabled ~= nil and s.cover_cache_max_mb or nil
	local ttl_minutes = s and s.cover_cache_enabled ~= nil and s.cover_cache_ttl_minutes or nil
	menu._cover_generation = menu._cover_generation or 0
	local generation = menu._cover_generation
	local memory = CoverLoader.getMemory(menu)
	local render_callback = function(url, content)
		local items = items_by_url[url]
		if not items then return logger.warn("OPDS Sync", "CoverLoader:", "No items for URL:", url) end
		local index = 0
		local function render_next()
			if menu._cover_generation ~= generation then return end
			index = index + 1
			local entry, widget = items[index].entry, items[index].widget
			local ok, cover_bb = pcall(RenderImage.renderImageData, RenderImage, content, #content, false, menu.cover_width, menu.cover_height)
			if menu._cover_generation ~= generation then
				if ok and cover_bb then cover_bb:free() end
				return
			end
			local rendered = ok and cover_bb
			local release = rendered and memory:add(entry, cover_bb)
			if not rendered then logger.warn("OPDS Sync", "CoverLoader:", "Failed to render cover:", tostring(cover_bb)) end
			entry.lazy_load_cover, entry.cover_failed = false, not rendered
			widget.entry = entry
			widget:update()
			if release then release() end
			if index < #items then return render_next end
		end
		return render_next()
	end
	local batch, halt = Covers.loadImages(urls, render_callback, menu.root_catalog_username, menu.root_catalog_password,
		cache_enabled, max_mb, ttl_minutes, not s or s.cover_parallel_downloads ~= false, menu.root_catalog_url or false)
	menu._cover_batch, batch.pause_until = batch, menu._cover_pause_until
	menu._items_to_update = {}
	return halt
end

function CoverLoader.cleanup(menu)
	CoverLoader.stopLoading(menu)
	if menu.item_group then menu.item_group:clear() end
	if menu._cover_memory then menu._cover_memory:clear() end
	menu._cover_memory, menu._cover_item_table, menu._cover_prefetch_context = nil, nil, nil
end
return CoverLoader
