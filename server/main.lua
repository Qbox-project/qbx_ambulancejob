local sharedConfig = require 'config.shared'
local alertCooldown = 30000
local requestCooldown = 10000
local maxAlertLength = 200

---@alias source number

---@type table<number, number> time of the last automatic alert about a player
local lastAlerts = {}

---@type table<string, table<number, number>> time of the last alert per kind and player
local lastRequests = { help = {}, emergency = {}, laststand = {}, call = {} }

---@type table<string, true> citizen ids whose current death was already reported
local reportedDeaths = {}

local function arePlayersNearby(source, targetSource, maxDistance)
	if type(source) ~= 'number' or type(targetSource) ~= 'number' then return false end
	if GetPlayerRoutingBucket(source) ~= GetPlayerRoutingBucket(targetSource) then return false end

	local sourcePed = GetPlayerPed(source)
	local targetPed = GetPlayerPed(targetSource)
	if sourcePed == 0 or targetPed == 0 then return false end

	return #(GetEntityCoords(sourcePed) - GetEntityCoords(targetPed)) <= maxDistance
end

lib.callback.register('qbx_ambulancejob:server:getPlayerStatus', function(source, targetSrc)
	if type(targetSrc) ~= 'number' then return end

	local player = exports.qbx_core:GetPlayer(source)
	local target = exports.qbx_core:GetPlayer(targetSrc)
	if not player or player.PlayerData.job.type ~= 'ems' or not target or not arePlayersNearby(source, targetSrc, 10.0) then return end

	return exports.qbx_medical:GetPlayerStatus(targetSrc)
end)

local function alertAmbulance(src, text)
	local ped = GetPlayerPed(src)
	local coords = GetEntityCoords(ped)
	local players = exports.qbx_core:GetQBPlayers()
	for _, v in pairs(players) do
		if v.PlayerData.job.type == 'ems' and v.PlayerData.job.onduty then
			TriggerClientEvent('hospital:client:ambulanceAlert', v.PlayerData.source, coords, text)
		end
	end
end

---@param kind string
---@param src number
---@return boolean
local function canRequestAlert(kind, src)
	local requests, now = lastRequests[kind], GetGameTimer()
	if requests[src] and now - requests[src] < requestCooldown then return false end
	requests[src] = now
	return true
end

local function registerArmory()
	for _, armory in pairs(sharedConfig.locations.armory) do
		exports.ox_inventory:RegisterShop(armory.shopType, armory)
	end
end

local function registerStashes()
    for _, stash in pairs(sharedConfig.locations.stash) do
        exports.ox_inventory:RegisterStash(stash.name, stash.label, stash.slots, stash.weight, stash.owner, stash.groups, stash.location)
    end
end

RegisterNetEvent('hospital:server:ambulanceAlert', function(text)
	if GetInvokingResource() then return end
	local src = source
	if not exports.qbx_core:GetPlayer(src) or not canRequestAlert('help', src) then return end
	alertAmbulance(src, type(text) == 'string' and text:sub(1, maxAlertLength) or locale('info.civ_down'))
end)

RegisterNetEvent('hospital:server:emergencyAlert', function()
	if GetInvokingResource() then return end
	local src = source
	local player = exports.qbx_core:GetPlayer(src)
	if not player or not canRequestAlert('emergency', src) then return end
	alertAmbulance(src, locale('info.ems_down', player.PlayerData.charinfo.lastname))
end)

RegisterNetEvent('qbx_medical:server:onPlayerLaststand', function()
	if GetInvokingResource() then return end
	local src = source
	if not canRequestAlert('laststand', src) then return end
	lastAlerts[src] = GetGameTimer()
	alertAmbulance(src, locale('info.civ_down'))
end)

---@param playerId number
RegisterNetEvent('hospital:server:TreatWounds', function(playerId)
	if GetInvokingResource() then return end
	if type(playerId) ~= 'number' then return end

	local src = source
	local player = exports.qbx_core:GetPlayer(src)
	local patient = exports.qbx_core:GetPlayer(playerId)
	if not player or player.PlayerData.job.type ~= 'ems' or not patient or not arePlayersNearby(src, playerId, 10.0) then return end

	if exports.ox_inventory:RemoveItem(src, 'bandage', 1) then
        exports.qbx_medical:Heal(patient.PlayerData.source)
    else
        exports.qbx_core:Notify(src, locale('error.no_bandage'), 'error')
    end
end)

---@param playerId number
RegisterNetEvent('hospital:server:RevivePlayer', function(playerId)
	if GetInvokingResource() then return end
	if type(playerId) ~= 'number' then return end

	local player = exports.qbx_core:GetPlayer(source)
	local patient = exports.qbx_core:GetPlayer(playerId)
	if not player or not patient or not arePlayersNearby(source, playerId, 10.0) then return end

    if player.PlayerData.job.type ~= 'ems' then
        lib.logger(source, 'RevivePlayer', ('"%s" triggered event for "%s" bus was missing the required job'):format(player.PlayerData.citizenid, patient.PlayerData.citizenid or ''))
        return
    end

	if exports.ox_inventory:RemoveItem(player.PlayerData.source, 'firstaid', 1) then
        exports.qbx_medical:Revive(patient.PlayerData.source)
    else
        exports.qbx_core:Notify(player.PlayerData.source, locale('error.no_firstaid'), 'error')
    end
end)

---@param targetId number
RegisterNetEvent('hospital:server:UseFirstAid', function(targetId)
	if GetInvokingResource() then return end
	if type(targetId) ~= 'number' then return end

	local src = source
	local player = exports.qbx_core:GetPlayer(src)
	local target = exports.qbx_core:GetPlayer(targetId)
	if not player or not target or not arePlayersNearby(src, targetId, 10.0) then return end
	if exports.ox_inventory:Search(src, 'count', 'firstaid') < 1 then return end

	local canHelp = lib.callback.await('hospital:client:canHelp', targetId)
	if not canHelp then
		exports.qbx_core:Notify(src, locale('error.cant_help'), 'error')
		return
	end

	TriggerClientEvent('hospital:client:HelpPerson', src, targetId)
end)

lib.callback.register('qbx_ambulancejob:server:getNumDoctors', function()
	return exports.qbx_core:GetDutyCountType('ems')
end)

lib.addCommand('911e', {
    help = locale('info.ems_report'),
    params = {
        {name = 'message', help = locale('info.message_sent'), type = 'longString', optional = true},
    }
}, function(source, args)
	if not canRequestAlert('call', source) then
		exports.qbx_core:Notify(source, locale('info.dr_alert'), 'inform')
		return
	end
	local message = args.message or locale('info.civ_call')
	local ped = GetPlayerPed(source)
	local coords = GetEntityCoords(ped)
	local players = exports.qbx_core:GetQBPlayers()
	for _, v in pairs(players) do
		if v.PlayerData.job.type == 'ems' and v.PlayerData.job.onduty then
			TriggerClientEvent('hospital:client:ambulanceAlert', v.PlayerData.source, coords, message)
		end
	end
end)

---@param src number
---@param event string
local function triggerEventOnEmsPlayer(src, event)
	local player = exports.qbx_core:GetPlayer(src)
	if player.PlayerData.job.type ~= 'ems' then
		exports.qbx_core:Notify(src, locale('error.not_ems'), 'error')
		return
	end

	TriggerClientEvent(event, src)
end

lib.addCommand('status', {
    help = locale('info.check_health'),
}, function(source)
	triggerEventOnEmsPlayer(source, 'hospital:client:CheckStatus')
end)

lib.addCommand('heal', {
    help = locale('info.heal_player'),
}, function(source)
	triggerEventOnEmsPlayer(source, 'hospital:client:TreatWounds')
end)

lib.addCommand('revivep', {
    help = locale('info.revive_player'),
}, function(source)
	triggerEventOnEmsPlayer(source, 'hospital:client:RevivePlayer')
end)

-- Items
---@param src number
---@param item table
---@param event string
local function triggerItemEventOnPlayer(src, item, event)
	local player = exports.qbx_core:GetPlayer(src)
	if not player then return end

	if exports.ox_inventory:Search(src, 'count', item.name) == 0 then return end

	local removeItem = lib.callback.await(event, src)
	if not removeItem then return end

	exports.ox_inventory:RemoveItem(src, item.name, 1)
end

exports.qbx_core:CreateUseableItem('ifaks', function(source, item)
	triggerItemEventOnPlayer(source, item, 'hospital:client:UseIfaks')
end)

exports.qbx_core:CreateUseableItem('bandage', function(source, item)
	triggerItemEventOnPlayer(source, item, 'hospital:client:UseBandage')
end)

exports.qbx_core:CreateUseableItem('painkillers', function(source, item)
	triggerItemEventOnPlayer(source, item, 'hospital:client:UsePainkillers')
end)

exports.qbx_core:CreateUseableItem('firstaid', function(source, item)
	triggerItemEventOnPlayer(source, item, 'hospital:client:UseFirstAid')
end)

local function onPlayerDied()
	if GetInvokingResource() then return end
	local src = source
	-- The death state is sent separately and can arrive after this event.
	Wait(500)

	local player = exports.qbx_core:GetPlayer(src)
	if not player or not player.PlayerData.metadata.isdead then return end

	local citizenId = player.PlayerData.citizenid
	if reportedDeaths[citizenId] then return end
	reportedDeaths[citizenId] = true

	local now = GetGameTimer()
	if lastAlerts[src] and now - lastAlerts[src] < alertCooldown then return end
	lastAlerts[src] = now
	alertAmbulance(src, locale('info.civ_died'))
end

RegisterNetEvent('qbx_medical:server:onPlayerDied', onPlayerDied)
RegisterNetEvent('qbx_medical:server:playerDied', onPlayerDied)

AddEventHandler('qbx_core:server:onSetMetaData', function(metadata, _, value, src)
	if metadata ~= 'isdead' or value then return end
	local player = exports.qbx_core:GetPlayer(src)
	if player then reportedDeaths[player.PlayerData.citizenid] = nil end
end)

AddEventHandler('playerDropped', function()
	lastAlerts[source] = nil
	for _, requests in pairs(lastRequests) do requests[source] = nil end
end)

AddEventHandler('onResourceStart', function(resource)
    if resource ~= GetCurrentResourceName() then return end

    registerArmory()
    registerStashes()
end)
