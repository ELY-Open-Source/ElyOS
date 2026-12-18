// ely-hyprland: the AI entry and the intent-aware workspaces of TASKS.md D59, as Lua functions under hl.plugin.ely.
#include <hyprland/src/ipc/s2/S2.hpp>
#include <hyprland/src/plugins/PluginAPI.hpp>

extern "C" {
#include <lauxlib.h>
#include <lua.h>
}

#include <map>
#include <optional>
#include <stdexcept>
#include <utility>

namespace {
    // An intent as the shell tells it: its ID and creation time, since a wipe numbers intents from 1 again; {0, 0} is none.
    using Intent = std::pair<lua_Integer, lua_Integer>;

    Intent current{0, 0};
    // The workspace each intent was first current on.
    std::map<Intent, lua_Integer> workspaces;

    void post(const std::string &data) {
        IPC::Socket2::sock()->postEvent({.event = "ely", .data = data});
    }

    // Pushes hl.<name>.
    void pushHl(lua_State *L, const char *name) {
        lua_getglobal(L, "hl");
        lua_getfield(L, -1, name);
        lua_remove(L, -2);
    }

    std::optional<lua_Integer> focusedWorkspace(lua_State *L) {
        pushHl(L, "get_active_workspace");
        lua_call(L, 0, 1);
        if (lua_isnil(L, -1)) {
            lua_pop(L, 1);
            return std::nullopt;
        }
        lua_getfield(L, -1, "id");
        const lua_Integer id = luaL_checkinteger(L, -1);
        lua_pop(L, 2);
        return id;
    }

    int ai(lua_State *) {
        post("ai");
        return 0;
    }

    // hl.plugin.ely.intent(id, created): posts ely>>intent,<id>,<created>,<the intent's workspace, 0 for none>.
    int intent(lua_State *L) {
        const Intent told{luaL_checkinteger(L, 1), luaL_checkinteger(L, 2)};
        luaL_argcheck(L, told.first >= 0, 1, "an intent ID is not negative");
        current = told;
        if (told.first != 0 && !workspaces.contains(told)) {
            const auto workspace = focusedWorkspace(L);
            if (!workspace)
                return luaL_error(L, "ely-hyprland: no workspace is focused for intent %d", static_cast<int>(told.first));
            workspaces[told] = *workspace;
        }
        const auto found = workspaces.find(told);
        post(std::format("intent,{},{},{}", told.first, told.second, found == workspaces.end() ? 0 : found->second));
        return 0;
    }

    // hl.plugin.ely.intent_focus(): focuses the current intent's workspace and posts ely>>intent_focus,<it, 0 for none>.
    int intentFocus(lua_State *L) {
        const auto found = workspaces.find(current);
        if (found == workspaces.end()) {
            post("intent_focus,0");
            return 0;
        }
        pushHl(L, "dispatch");
        pushHl(L, "dsp");
        lua_getfield(L, -1, "focus");
        lua_remove(L, -2);
        lua_newtable(L);
        lua_pushinteger(L, found->second);
        lua_setfield(L, -2, "workspace");
        lua_call(L, 1, 1);
        lua_call(L, 1, 1);
        lua_getfield(L, -1, "ok");
        const bool ok = lua_toboolean(L, -1);
        lua_pop(L, 2);
        if (!ok)
            return luaL_error(L, "ely-hyprland: focusing workspace %d failed", static_cast<int>(found->second));
        post(std::format("intent_focus,{}", found->second));
        return 0;
    }
} // namespace

APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    if (std::string{__hyprland_api_get_hash()} != __hyprland_api_get_client_hash())
        throw std::runtime_error("ely-hyprland: built for another Hyprland");
    for (const auto &[name, fn] : {std::pair{"ai", ai}, std::pair{"intent", intent}, std::pair{"intent_focus", intentFocus}}) {
        if (!HyprlandAPI::addLuaFunction(handle, "ely", name, fn))
            throw std::runtime_error(std::format("ely-hyprland: hl.plugin.ely.{} could not be added", name));
    }
    return {"ely-hyprland", "ElyOS: the AI entry and intent-aware workspaces", "ElyOS", "0.1"};
}
