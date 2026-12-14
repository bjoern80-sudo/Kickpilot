"""Kickbase integration for Home Assistant."""

from __future__ import annotations

import hashlib
from pathlib import Path

import aiohttp
import voluptuous as vol

from homeassistant.components.frontend import add_extra_js_url
from homeassistant.components.http import StaticPathConfig

from homeassistant.config_entries import ConfigEntry
from homeassistant.const import CONF_EMAIL, CONF_PASSWORD, Platform
from homeassistant.core import HomeAssistant, ServiceCall, ServiceResponse, SupportsResponse
from homeassistant.exceptions import ServiceValidationError
from homeassistant.helpers import config_validation as cv
from homeassistant.helpers.aiohttp_client import async_create_clientsession
from homeassistant.helpers.typing import ConfigType
from homeassistant.util import dt as dt_util

from .api import KickbaseApi
from .automation import KIND_BUYS, KIND_SALES, KIND_TREND, KIND_UPGRADE, KickbaseAutomation, Order
from .const import DOMAIN
from .coordinator import KickbaseCoordinator

PLATFORMS: list[Platform] = [Platform.BINARY_SENSOR, Platform.SELECT, Platform.SENSOR, Platform.SWITCH]

SERVICE_REFRESH_PLAN = "plan_aktualisieren"
SERVICE_SEND = "vorschlaege_senden"
SERVICE_EXECUTE = "vorschlaege_ausfuehren"
SERVICE_BID = "gebot_abgeben"
SERVICE_WITHDRAW = "gebot_zurueckziehen"
SERVICE_SELL = "spieler_verkaufen"
SERVICE_LINEUP = "aufstellung_setzen"
SINGLE_SERVICES = (SERVICE_BID, SERVICE_WITHDRAW, SERVICE_SELL, SERVICE_LINEUP)
SERVICE_BUDGET_ANCHOR = "konkurrenz_budget_anker"
SERVICE_BUDGETS = "konkurrenz_budgets_aktualisieren"

KIND = vol.In([KIND_BUYS, KIND_SALES, KIND_UPGRADE, KIND_TREND])

type KickbaseConfigEntry = ConfigEntry[KickbaseCoordinator]

CONFIG_SCHEMA = cv.config_entry_only_config_schema(DOMAIN)

CARD_FILE = Path(__file__).parent / "frontend" / "kickpilot-card.js"
CARD_URL = "/kickbase/kickpilot-card.js"


async def async_setup(hass: HomeAssistant, config: ConfigType) -> bool:
    """Serve the Kickpilot dashboard card and load it in every frontend session."""
    content = await hass.async_add_executor_job(CARD_FILE.read_bytes)
    version = hashlib.sha1(content).hexdigest()[:8]  # new file → new URL → no stale cache
    await hass.http.async_register_static_paths([StaticPathConfig(CARD_URL, str(CARD_FILE), True)])
    add_extra_js_url(hass, f"{CARD_URL}?v={version}")
    return True


async def async_setup_entry(hass: HomeAssistant, entry: KickbaseConfigEntry) -> bool:
    """Set up Kickbase from a config entry."""
    # Own session without cookie jar: the auth token is sent explicitly per request.
    session = async_create_clientsession(hass, cookie_jar=aiohttp.DummyCookieJar())
    api = KickbaseApi(session, entry.data[CONF_EMAIL], entry.data[CONF_PASSWORD])
    coordinator = KickbaseCoordinator(hass, entry, api)
    await coordinator.async_load_cache()
    await coordinator.async_config_entry_first_refresh()
    entry.runtime_data = coordinator

    automation = KickbaseAutomation(hass, entry, coordinator)
    await automation.async_load()
    coordinator.automation = automation
    coordinator.on_schedule = automation.async_on_schedule
    coordinator.async_setup_schedule()
    entry.async_on_unload(coordinator.async_cancel_schedule)
    entry.async_on_unload(coordinator.async_add_listener(automation.async_check_deadline))
    entry.async_on_unload(coordinator.async_add_listener(automation.async_check_lineup))
    entry.async_on_unload(coordinator.async_add_listener(automation.async_check_injuries))
    entry.async_on_unload(coordinator.async_add_listener(automation.async_check_trend_sales))
    entry.async_on_unload(coordinator.async_add_listener(automation.async_check_review))
    entry.async_on_unload(
        hass.bus.async_listen("mobile_app_notification_action", automation.async_handle_action)
    )

    await hass.config_entries.async_forward_entry_setups(entry, PLATFORMS)
    # Options changed (interval, times, …) → reload so they apply immediately.
    entry.async_on_unload(entry.add_update_listener(_async_options_updated))
    _register_services(hass)
    return True


def _automations(hass: HomeAssistant) -> list[KickbaseAutomation]:
    return [
        e.runtime_data.automation
        for e in hass.config_entries.async_loaded_entries(DOMAIN)
        if getattr(e.runtime_data, "automation", None)
    ]


def _register_services(hass: HomeAssistant) -> None:
    if hass.services.has_service(DOMAIN, SERVICE_REFRESH_PLAN):
        return

    async def _refresh_plan(call: ServiceCall) -> None:
        """Reload transfers + histories and recompute the plan (read-only)."""
        for e in hass.config_entries.async_loaded_entries(DOMAIN):
            c: KickbaseCoordinator = e.runtime_data
            if c.data:
                await c.async_refresh_history(c.data.managers)
            await c.async_refresh()

    async def _send(call: ServiceCall) -> ServiceResponse:
        tokens = [await a.async_send_proposals(call.data["art"]) for a in _automations(hass)]
        return {"auftraege": [t for t in tokens if t]}

    async def _execute(call: ServiceCall) -> ServiceResponse:
        """REAL transactions unless dry run is on. Needs an order token or a kind."""
        token = call.data.get("auftrag")
        kind = call.data.get("art")
        if not token and not kind:
            raise ServiceValidationError("auftrag oder art angeben")
        logs: list[str] = []
        for a in _automations(hass):
            if token:
                if token in a._orders:  # noqa: SLF001
                    logs += await a.async_confirm(token, "Aktion")
                continue
            items = a.current_items(kind)
            if items:
                logs += await a.async_execute(Order(a._token(), kind, items), source="Aktion")  # noqa: SLF001
        if token and not logs:
            raise ServiceValidationError(f"Auftrag {token} ist nicht (mehr) gültig")
        return {"protokoll": logs}

    def _single(action: str):
        """REAL transactions unless dry run is on. One league only (the first loaded)."""

        async def handler(call: ServiceCall) -> ServiceResponse:
            autos = _automations(hass)
            if not autos:
                raise ServiceValidationError("Keine Kickbase-Liga geladen")
            a = autos[0]
            pid = call.data.get("spieler_id")
            if action == SERVICE_BID:
                log = await a.async_bid(pid, call.data["betrag"])
            elif action == SERVICE_WITHDRAW:
                log = await a.async_withdraw(pid)
            elif action == SERVICE_SELL:
                log = await a.async_sell(pid)
            else:
                log = await a.async_set_lineup(call.data["formation"], call.data["spieler_ids"])
            return {"protokoll": log}

        return handler

    single_schemas = {
        SERVICE_BID: vol.Schema(
            {vol.Required("spieler_id"): cv.string, vol.Required("betrag"): vol.All(vol.Coerce(int), vol.Range(min=1))}
        ),
        SERVICE_WITHDRAW: vol.Schema({vol.Required("spieler_id"): cv.string}),
        SERVICE_SELL: vol.Schema({vol.Required("spieler_id"): cv.string}),
        SERVICE_LINEUP: vol.Schema(
            {vol.Required("formation"): cv.string, vol.Required("spieler_ids"): vol.All(cv.ensure_list, [cv.string])}
        ),
    }
    for name, schema in single_schemas.items():
        hass.services.async_register(
            DOMAIN, name, _single(name), schema=schema, supports_response=SupportsResponse.OPTIONAL
        )

    def _coordinator() -> KickbaseCoordinator:
        entries = hass.config_entries.async_loaded_entries(DOMAIN)
        if not entries:
            raise ServiceValidationError("Keine Kickbase-Liga geladen")
        return entries[0].runtime_data

    def _budgets_response(c: KickbaseCoordinator) -> ServiceResponse:
        return {
            "manager": [
                {"name": r.name, "ich": r.is_me, "budget": round(r.budget), "max_gebot": round(r.max_bid)}
                for r in c.data.rival_budgets
            ]
            if c.data
            else []
        }

    async def _budget_anchor(call: ServiceCall) -> ServiceResponse:
        """Read-only: stores the reset moment and the common start budget."""
        start, at = call.data.get("startbudget"), call.data.get("zeitpunkt")
        if at is not None and start is None:
            raise ServiceValidationError("Mit Zeitpunkt bitte auch das Startbudget angeben")
        c = _coordinator()
        await c.async_set_budget_anchor(start, dt_util.as_utc(at) if at else None)
        return _budgets_response(c)

    async def _budgets(call: ServiceCall) -> ServiceResponse:
        c = _coordinator()
        if c.data is None or c.data.budget_anchor is None:
            raise ServiceValidationError("Kein Budget-Anker: erst konkurrenz_budget_anker aufrufen")
        await c.async_refresh_budgets()
        return _budgets_response(c)

    hass.services.async_register(
        DOMAIN,
        SERVICE_BUDGET_ANCHOR,
        _budget_anchor,
        schema=vol.Schema(
            {vol.Optional("startbudget"): vol.All(vol.Coerce(float), vol.Range(min=0)), vol.Optional("zeitpunkt"): cv.datetime}
        ),
        supports_response=SupportsResponse.OPTIONAL,
    )
    hass.services.async_register(
        DOMAIN, SERVICE_BUDGETS, _budgets, supports_response=SupportsResponse.OPTIONAL
    )
    hass.services.async_register(DOMAIN, SERVICE_REFRESH_PLAN, _refresh_plan)
    hass.services.async_register(
        DOMAIN,
        SERVICE_SEND,
        _send,
        schema=vol.Schema({vol.Required("art"): KIND}),
        supports_response=SupportsResponse.OPTIONAL,
    )
    hass.services.async_register(
        DOMAIN,
        SERVICE_EXECUTE,
        _execute,
        schema=vol.Schema({vol.Optional("auftrag"): cv.string, vol.Optional("art"): KIND}),
        supports_response=SupportsResponse.OPTIONAL,
    )


async def _async_options_updated(hass: HomeAssistant, entry: KickbaseConfigEntry) -> None:
    await hass.config_entries.async_reload(entry.entry_id)


async def async_unload_entry(hass: HomeAssistant, entry: KickbaseConfigEntry) -> bool:
    """Unload a config entry."""
    unloaded = await hass.config_entries.async_unload_platforms(entry, PLATFORMS)
    if unloaded and len(hass.config_entries.async_loaded_entries(DOMAIN)) <= 1:
        for service in (
            SERVICE_REFRESH_PLAN, SERVICE_SEND, SERVICE_EXECUTE, *SINGLE_SERVICES, SERVICE_BUDGET_ANCHOR, SERVICE_BUDGETS
        ):
            hass.services.async_remove(DOMAIN, service)
    return unloaded
