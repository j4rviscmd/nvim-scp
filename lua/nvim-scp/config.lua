--- Defaults + user config merge, overridden by environment variables.
--- Validated lazily: commands error on first use when `host` is unset (see init.lua).
local M = {
  config = {
    host = nil, -- REQUIRED before use. Host name in ~/.ssh/config
    remote_base_path = "~", -- remote browse start point ("~" is expanded by the remote shell)
  },
}

local function apply_env(config)
  local host = vim.env.NVIM_SCP_HOST
  -- Why: an exported-but-empty variable carries no usable value, so it counts as unset and keeps the setup() value.
  if host and host ~= "" then
    config.host = host
  end
  local base = vim.env.NVIM_SCP_REMOTE_BASE_PATH
  if base and base ~= "" then
    config.remote_base_path = base
  end
  return config
end

---@param user_opts table|nil
function M.setup(user_opts)
  M.config = apply_env(vim.tbl_deep_extend("force", M.config, user_opts or {}))
  return M.config
end

-- Why: lazy.nvim skips setup() when the spec has no opts, so env vars are applied at load time too.
apply_env(M.config)

return M
