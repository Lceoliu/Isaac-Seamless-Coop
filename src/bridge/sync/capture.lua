return function(fields)
    local Map, Location = fields.map, fields.location
    local Actor = fields.actor
    -- One immutable capture generation per (floor epoch, tick). Peer-specific
    -- room/visual/event projections share common data and encoded fragments.
    return function(deps)
        local native, encode, worldSchema = deps.native, deps.encode, deps.schema
        local entity, inventory, sprite = deps.entity, deps.inventory, deps.sprite
        local poop, craftingBag = deps.poop, deps.craftingBag
        local captureTick, captureEpoch, captureActors = nil, nil, {}
        local captureVisuals, compactVisuals = {}, {}
        local inventoryCatalog, projectedRooms, slimmedActors, layerActors = {}, {}, {}, {}
        local captureEncoded, locations, shared = {}, nil, nil
        local captureStarted = 0
        local previousActors, previousEncoded, previousMap = {}, {}, {}
        local currentMap, currentGrids, fullMap = {}, {}, nil
        local roomState = deps.roomFactory()
        local function reset()
            if deps.combatVisuals then
                deps.combatVisuals.reset()
            end
            captureTick, captureEpoch = nil, nil
            captureActors, captureVisuals, compactVisuals, captureEncoded = {}, {}, {}, {}
            previousActors, previousEncoded, previousMap, currentMap = {}, {}, {}, {}
            currentGrids = {}
            inventoryCatalog, projectedRooms, slimmedActors, layerActors = {}, {}, {}, {}
            locations, shared, fullMap = nil, nil, nil
            roomState = deps.roomFactory()
            -- netfix-seam:begin S201 tft_net_opt: clear frozen progress cache on capture reset
            local syncOpt = rawget(_G, "_NetfixModeSync")
            if syncOpt and syncOpt.resetProgress then
                syncOpt.resetProgress(reset)
            end
            -- netfix-seam:end S201
        end
        local function readMap(level, requests, view)
            local map, included = {}, {}
            local function addRoom(d, index, dimension, hidePickups)
                local key = dimension .. ":" .. index .. (hidePickups and ":private" or "")
                if included[key] then
                    return
                end
                included[key] = true
                local value = currentMap[key]
                if value then
                    map[#map + 1] = value
                    return
                end
                value = {
                    [Map.index] = index,
                    [Map.display] = d.DisplayFlags,
                    [Map.visited] = d.VisitedCount,
                    [Map.clear] = d.Clear,
                    [Map.clearCount] = d.ClearCount,
                    [Map.flags] = d.Flags,
                    [Map.dimension] = dimension,
                    -- Remote layout preparation does not need the minimap's saved loot.
                    [Map.pickups] = hidePickups and string.pack(">i4i4", dimension, index)
                        or native.map_pickups(index, dimension),
                    [Map.layout] = native.room_layout(index, dimension),
                }
                local prior = previousMap[key]
                local same = prior ~= nil
                if prior then
                    for field, entry in ipairs(value) do
                        if prior[field] ~= entry then
                            same = false
                            break
                        end
                    end
                end
                if same then
                    value = prior
                end
                currentMap[key] = value
                captureEncoded[value] = previousEncoded[value] or false
                map[#map + 1] = value
            end
            if requests then
                local rooms = {}
                for _, at in pairs(requests) do
                    local occupied = false
                    if at.index < 0 then
                        for _, position in pairs(locations) do
                            if
                                position.index == at.index
                                and position.dimension == at.dimension
                            then
                                occupied = true
                                break
                            end
                        end
                    end
                    if at.index >= 0 or occupied then
                        local d = level:GetRoomByIdx(at.index, at.dimension)
                        if d and d.Data and (at.index < 0 or d.SafeGridIndex == at.index) then
                            rooms[#rooms + 1] = { d = d, at = at }
                        end
                    end
                end
                if #rooms > 0 then
                    table.sort(rooms, function(a, b)
                        local ai = a.at.index < 0 and math.huge or a.d.ListIndex
                        local bi = b.at.index < 0 and math.huge or b.d.ListIndex
                        return ai == bi and a.at.index < b.at.index or ai < bi
                    end)
                    for _, entry in ipairs(rooms) do
                        local at = entry.at
                        addRoom(
                            entry.d,
                            at.index,
                            at.dimension,
                            view and (view.index ~= at.index or view.dimension ~= at.dimension)
                        )
                    end
                    return map
                end
            end
            if fullMap then
                return fullMap
            end
            local rooms = level:GetRooms()
            for i = 0, rooms.Size - 1 do
                local d = rooms:Get(i)
                for dimension = 0, 2 do
                    local match = level:GetRoomByIdx(d.SafeGridIndex, dimension)
                    if match and match.Data and match.ListIndex == d.ListIndex then
                        addRoom(d, d.SafeGridIndex, dimension)
                        break
                    end
                end
            end
            -- Off-map descriptors are absent from Level:GetRooms(). Remote
            -- actor inventory still needs their native room metadata.
            for _, at in pairs(locations) do
                if at.index < 0 then
                    local d = level:GetRoomByIdx(at.index, at.dimension)
                    assert(d and d.Data, "Missing occupied special-room descriptor")
                    addRoom(d, at.index, at.dimension)
                end
            end
            fullMap = map
            captureEncoded[map] = false
            return map
        end
        local function capture(slot, tick, layered, detailBudget)
            local game = deps.game()
            local level = game:GetLevel()
            local epoch = native.net_floor_epoch()
            if captureTick ~= tick or captureEpoch ~= epoch then
                previousActors = captureEpoch == epoch and captureActors or {}
                previousMap = captureEpoch == epoch and currentMap or {}
                previousEncoded = {}
                -- Carry only reusable stable fragments, not the prior room's
                -- entity graph and all its encoded bytes.
                for _, actor in pairs(previousActors) do
                    local items = actor[Actor.inventory][fields.inventory.items]
                    if items then
                        previousEncoded[items] = captureEncoded[items]
                    end
                end
                for _, record in pairs(previousMap) do
                    previousEncoded[record] = captureEncoded[record]
                end
                if captureEpoch == epoch then
                    for grids in pairs(currentGrids) do
                        previousEncoded[grids] = captureEncoded[grids]
                    end
                end
                currentMap, currentGrids = {}, {}
                captureTick, captureEpoch = tick, epoch
                captureStarted = deps.clock and deps.clock() or 0
                captureActors, captureVisuals, compactVisuals, captureEncoded = {}, {}, {}, {}
                inventoryCatalog, projectedRooms, slimmedActors, layerActors = {}, {}, {}, {}
                locations, shared, fullMap = nil, nil, nil
            end
            locations = locations or native.rooms_positions()
            local actors = {}
            local view = assert(locations[tostring(slot)])
            local syncOpt = rawget(_G, "_NetfixModeSync")
            local modeOptimized = syncOpt
                and syncOpt.isEffective(native, slot)
                and syncOpt.isModeEnabled(native, shared and shared.challenge)
            local omitChargeBars = layered and modeOptimized
            local localVisuals = omitChargeBars and compactVisuals or captureVisuals
            for index = 0, game:GetNumPlayers() - 1 do
                local p = deps.player(index)
                local base = captureActors[index]
                if not base then
                    base = {
                        [Actor.index] = index,
                        [Actor.controller] = native.player_owner(p),
                        [Actor.inventory] = inventory(
                            p,
                            inventoryCatalog,
                            previousActors[index] and previousActors[index][Actor.inventory]
                        ),
                        [Actor.visuals] = {},
                        [Actor.pose] = false,
                        [Actor.poop] = poop.capture(p),
                        [Actor.craftingBag] = craftingBag.capture(p),
                        [Actor.temporaryEffects] = deps.temporaryEffects.capture(p),
                        [Actor.babySkin] = p:GetBabySkin(),
                    }
                    captureActors[index] = base
                    local items = base[Actor.inventory][fields.inventory.items]
                    if items then
                        captureEncoded[items] = previousEncoded[items] or false
                    end
                end
                local position = locations[tostring(base[Actor.controller] - 1)]
                if
                    position
                    and position.index == view.index
                    and position.dimension == view.dimension
                then
                    local full = localVisuals[index]
                    if not full then
                        local actorEntity
                        -- Held entities and minecarts use room-local indices.
                        -- Resolve them in the actor's room, including remote views.
                        assert(native.rooms_with_player(base[Actor.controller] - 1, function()
                            actorEntity = entity(p)
                        end))
                        local visuals = {}
                        for _, s in
                            ipairs(
                                assert(
                                    native.actor_sprites(
                                        index,
                                        p:GetSprite(),
                                        omitChargeBars == true
                                    ),
                                    "Native actor visual layout mismatch"
                                )
                            )
                        do
                            visuals[#visuals + 1] = s and sprite(s)
                        end
                        full = {
                            [Actor.index] = index,
                            [Actor.controller] = base[Actor.controller],
                            [Actor.entity] = actorEntity,
                            [Actor.inventory] = base[Actor.inventory],
                            [Actor.visuals] = visuals,
                            [Actor.pose] = assert(native.actor_pose(p:GetSprite())),
                            [Actor.poop] = base[Actor.poop],
                            [Actor.craftingBag] = base[Actor.craftingBag],
                            [Actor.temporaryEffects] = base[Actor.temporaryEffects],
                            [Actor.babySkin] = base[Actor.babySkin],
                        }
                        localVisuals[index] = full
                    end
                    actors[#actors + 1] = full
                else
                    -- A visible actor already has a complete entity tuple. Only
                    -- collect its nonvisual tuple if another room needs it.
                    base[Actor.entity] = base[Actor.entity] or entity(p, false)
                    actors[#actors + 1] = base
                end
                local shared = actors[#actors]
                if captureEncoded[shared] == nil then
                    captureEncoded[shared] = false
                end
            end
            if not shared then
                local loc = {}
                local heads = native.rooms_heads()
                for player = 0, native.max_players - 1 do
                    local at = locations[tostring(player)]
                    if at then
                        local position = deps.player(heads[tostring(player)]).Position
                        loc[#loc + 1] = {
                            [Location.slot] = player,
                            [Location.dimension] = at.dimension,
                            [Location.index] = at.index,
                            [Location.x] = position.X,
                            [Location.y] = position.Y,
                        }
                    end
                end
                deps.reconcileShared(level, actors)
                shared = {
                    frame = game:GetFrameCount(),
                    captured = captureStarted,
                    stage = level:GetStage(),
                    stageType = level:GetStageType(),
                    connected = native.rooms_connected(),
                    locations = loc,
                    -- netfix-seam:begin S202 tft_net_opt: freeze progress once per floor epoch in autochess
                    progress = (rawget(_G, "_NetfixModeSync") and _NetfixModeSync.freezeProgress)
                            and _NetfixModeSync.freezeProgress(
                                reset,
                                epoch,
                                native.net_progress,
                                native
                            )
                        or native.net_progress(),
                    -- netfix-seam:end S202
                    epoch = epoch,
                    curses = deps.curses.capture(level),
                    greed = deps.greed.capture(),
                    deals = deps.deals.capture(),
                    pills = deps.pills.capture(),
                    glitched = deps.glitched.capture(),
                    modStates = deps.modStates and deps.modStates() or false,
                    challenge = deps.challenge and deps.challenge() or false,
                }
                -- Memoize only immutable tuples; per-peer event queues still drain
                -- separately, even when both peers are looking at the same room.
                captureEncoded[shared.locations] = false
            end
            local room, particles = roomState(slot, tick, epoch, view, layered and modeOptimized)
            local grids = room[fields.room.grids]
            if grids then
                currentGrids[grids] = true
                captureEncoded[grids] = captureEncoded[grids] or previousEncoded[grids] or false
            end
            if captureEncoded[room] == nil then
                captureEncoded[room] = false
            end
            local value = {}
            for name, field in pairs(shared) do
                value[name] = field
            end
            value.tick, value.actors, value.slot, value.room = tick, actors, slot, room

            local requests = layered
                and syncOpt
                and syncOpt.mapRequests
                and syncOpt.mapRequests(native, shared.challenge, slot, view, modeOptimized)
            value.map = readMap(level, requests, modeOptimized and view)
            if deps.projectMap then
                value.map = deps.projectMap(value.map, slot)
            end
            -- netfix-seam:begin S203 tft_net_opt: prune map and slim off-room actors per peer in autochess
            local _, fastShared
            if syncOpt and syncOpt.projectView then
                _, fastShared = syncOpt.projectView(
                    value,
                    shared,
                    slot,
                    view,
                    locations,
                    fields,
                    native,
                    nil,
                    layered and slimmedActors or nil,
                    modeOptimized
                )
            end
            -- netfix-seam:end S203
            value.sound = deps.audio.capture(slot, view)
            value.presentation = native.presentation_events(slot)
            value.items = deps.items.capture(slot)
            value.combat = native.combat_events and assert(native.combat_events(slot)) or nil
            if layered then
                local realtime, stable, detail = deps.layers.split(
                    value,
                    captureEncoded,
                    projectedRooms,
                    detailBudget,
                    fastShared and layerActors
                )
                if deps.combatVisuals then
                    realtime.room[fields.room.entities] = deps.combatVisuals.project(
                        realtime.room[fields.room.entities],
                        actors,
                        particles,
                        slot,
                        epoch,
                        view,
                        tick,
                        detailBudget,
                        particles and deps.requiredEffects(slot) or 0
                    )
                end
                local bytes = deps.combatFrame.encode(realtime, worldSchema, encode, captureEncoded)
                return bytes, encode(stable, captureEncoded), detail
            end
            return encode(worldSchema.pack(value), captureEncoded)
        end
        return { capture = capture, reset = reset }
    end
end
