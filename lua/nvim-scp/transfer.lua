--- scp execution, path building, overwrite check, notifications.
--- All transfers run async via vim.system; args are lists, so only remote paths
--- need shell quoting (ssh joins them and the remote shell re-splits them).
--- Transfers surface as fidget progress handles; failures and one-shot
--- messages as fidget notifications.
local config = require("nvim-scp.config")
local fidget = require("fidget")
local progress = require("fidget.progress")

local M = {}

--- Last non-empty lines of a command output, for failure notifications.
-- Note: scp's actionable errors ("lost connection", "No such file") land at the
-- END of stderr — hence tail lines, not head
local function last_lines(s, n)
  local lines = vim.split(s or "", "\n")
  local out = {}
  for i = math.max(1, #lines - n + 1), #lines do
    local l = lines[i]:gsub("%s+$", "")
    if l ~= "" then
      table.insert(out, l)
    end
  end
  return table.concat(out, "\n")
end

--- Local path in scp-friendly form: Windows OpenSSH accepts "C:/..." with forward slashes.
local function to_scp_local(path)
  if vim.fn.has("win32") == 1 then
    return (path:gsub("\\", "/"))
  end
  return path
end

--- Join a remote dir and a name. "~" stays the root anchor ("~/foo", never "~//foo").
--- Exported: browser.lua uses it to build child paths while descending.
function M.join_remote(dir, name)
  dir = dir:gsub("/+$", "")
  if dir == "" or dir == "/" then
    return "/" .. name
  end
  return dir .. "/" .. name
end

--- Quote one remote path so the remote shell sees it as a single word: ssh
--- joins its argv with spaces and the remote shell re-splits them.
--- A leading "~" (or "~user") and the "/" after it stay outside the quotes,
--- because the remote shell only expands an unquoted "~" (`~/'x y'` expands,
--- `~'/x y'` does not). A "~" that does not end at a "/" or the end of the
--- path is literal, so the whole path is quoted. Exported: browser.lua uses it
--- for every ssh remote command.
function M.quote_remote(path)
  local function quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
  end
  local tilde, rest = path:match("^(~[%w._%-]*)(.*)$")
  if tilde and (rest == "" or rest:sub(1, 1) == "/") then
    if rest == "" or rest == "/" then
      return path
    end
    return tilde .. "/" .. quote(rest:sub(2))
  end
  return quote(path)
end

--- Whether scp speaks the legacy SCP protocol, which runs the remote path
--- through the remote shell (quoting required). OpenSSH >= 9 defaults to SFTP
--- mode, which sends the path verbatim (quoting would become part of it).
--- Probed once with `ssh -V` (same OpenSSH suite as scp); unparsable output or
--- a missing binary keeps the modern default.
local scp_legacy = nil
local function with_scp_mode(cb)
  if scp_legacy ~= nil then
    cb(scp_legacy)
    return
  end
  local spawn_ok = pcall(vim.system, { "ssh", "-V" }, { text = true }, function(res)
    vim.schedule(function()
      -- Note: ssh -V prints the version on stderr; stdout is read as a fallback
      local out = (res.stderr or "") .. (res.stdout or "")
      local major = tonumber(out:match("OpenSSH[^%d]*(%d+)"))
      scp_legacy = major ~= nil and major < 9
      cb(scp_legacy)
    end)
  end)
  if not spawn_ok then
    scp_legacy = false
    cb(scp_legacy)
  end
end

--- scp's remote argument: only the legacy protocol needs the path quoted.
local function remote_spec(host, path, legacy)
  if legacy then
    return host .. ":" .. M.quote_remote(path)
  end
  return host .. ":" .. path
end

--- Run scp asynchronously. `desc` is shown in the transfer progress handle;
--- success finishes it silently, failure re-labels it and also notifies the
--- stderr tail (progress items leave no history, so details go to a
--- notification).
--- `on_done(ok)` fires after the transfer settles (called from a main-loop callback).
--- `diagnose` runs only on failure: it receives `report(cause?)` and may call
--- it (from any callback depth) with a human-readable cause line to show above
--- the raw stderr tail.
local function run_scp(args, desc, on_done, diagnose)
  local handle = progress.handle.create({
    -- Note: lsp_client.name is fidget's default notification_group key, so this
    -- labels/groups the item as "nvim-scp" instead of fidget's "fidget" default
    lsp_client = { name = "nvim-scp" },
    title = "Transferring",
    message = desc,
  })
  -- Why report+finish, not cancel(): a failed run is not a cancelled run.
  -- cancel() would not error here (cancellable defaults to true in fidget's
  -- handle.create), but it would mislabel the failure as a cancellation
  local function fail(msg)
    handle:report({ message = "failed" })
    handle:finish()
    fidget.notify(msg, vim.log.levels.ERROR)
    if on_done then
      on_done(false)
    end
  end
  local spawn_ok, spawn_err = pcall(vim.system, args, { text = true }, function(res)
    vim.schedule(function()
      if res.code == 0 then
        handle:finish()
        if on_done then
          on_done(true)
        end
        return
      end
      local function report(cause)
        local msg = "nvim-scp: failed (" .. desc .. ")"
        if cause then
          msg = msg .. "\ncause: " .. cause
        end
        msg = msg .. "\n" .. last_lines(res.stderr, 5)
        fail(msg)
      end
      diagnose(report)
    end)
  end)
  -- Why pcall: vim.system raises synchronously when the binary is missing
  -- (e.g. no scp on PATH); without this the progress handle never finishes
  if not spawn_ok then
    fail("nvim-scp: failed (" .. desc .. ")\n" .. tostring(spawn_err))
  end
end

-- Caution: when the existing target is a directory, scp -r merges/overwrites
-- into it (it never deletes the dir first); the pre-check detects the name
-- only, so one confirm covers the whole dir
local function ask_overwrite(prompt, then_run)
  vim.ui.select({ "Overwrite", "Cancel" }, { prompt = prompt }, function(choice)
    if choice == "Overwrite" then
      then_run()
    else
      fidget.notify("nvim-scp: cancelled", vim.log.levels.INFO)
    end
  end)
end

--- Check remote existence asynchronously.
--- `then_run(exists)` on success, nil after a connection error (already reported).
local function remote_exists(host, remote_path, then_run)
  -- Why: BatchMode=yes on every ssh/scp call — key-auth only by design, so a
  -- dead tunnel fails fast instead of hanging on a password prompt
  -- (README.md "Behavior notes")
  vim.system(
    { "ssh", "-o", "BatchMode=yes", host, "test", "-e", M.quote_remote(remote_path) },
    { text = true },
    function(res)
      vim.schedule(function()
        if res.code == 0 then
          then_run(true)
        elseif res.code == 1 then
          then_run(false)
        else
          -- 255 etc: ssh itself failed (tunnel down, unknown host). Don't treat as "missing".
          fidget.notify("nvim-scp: ssh check failed\n" .. last_lines(res.stderr, 3), vim.log.levels.ERROR)
        end
      end)
    end
  )
end

--- Upload `local_path` (file or dir) into `remote_dir`.
--- `on_done(ok)` fires only after a transfer attempt; it is NOT called when the
--- overwrite check is cancelled or fails (those paths notify on their own).
function M.push(local_path, remote_dir, on_done)
  local host = config.config.host
  local name = vim.fs.basename(to_scp_local(local_path))
  local desc = "uploading " .. name .. " -> " .. host .. ":" .. remote_dir

  local function start()
    with_scp_mode(function(legacy)
      -- Note: -r is passed even for single files — harmless for a plain file, so
      -- one code path serves both file and dir transfers
      local args = {
        "scp",
        "-o",
        "BatchMode=yes",
        "-r",
        to_scp_local(local_path),
        remote_spec(host, remote_dir, legacy),
      }
      -- Why: SFTP-mode scp (OpenSSH >= 9 default) reports a permission failure
      -- on the remote dir as the misleading "stat remote: No such file or
      -- directory"; `test -w` after failure recovers the real cause
      local function diagnose(report)
        vim.system(
          { "ssh", "-o", "BatchMode=yes", host, "test", "-w", M.quote_remote(remote_dir) },
          { text = true },
          function(res)
            vim.schedule(function()
              if res.code == 1 then
                report("no write access to " .. host .. ":" .. remote_dir)
              else
                -- 0 = writable (failure is something else), 255 = ssh itself broken
                report()
              end
            end)
          end
        )
      end
      run_scp(args, desc, on_done, diagnose)
    end)
  end

  local target = M.join_remote(remote_dir, name)
  remote_exists(host, target, function(exists)
    if exists then
      ask_overwrite("nvim-scp: overwrite " .. host .. ":" .. target .. "?", start)
    else
      start()
    end
  end)
end

--- Download `remote_path` (file or dir) into `local_dir`.
--- Same on_done contract as push().
function M.pull(remote_path, local_dir, on_done)
  local host = config.config.host
  local name = vim.fs.basename(remote_path)
  local desc = "downloading " .. host .. ":" .. remote_path .. " -> " .. local_dir

  local function start()
    with_scp_mode(function(legacy)
      local args = {
        "scp",
        "-o",
        "BatchMode=yes",
        "-r",
        remote_spec(host, remote_path, legacy),
        to_scp_local(local_dir),
      }
      -- Local twin of push()'s diagnose: libuv access check, synchronous
      local function diagnose(report)
        if vim.uv.fs_access(to_scp_local(local_dir), "W") == false then
          report("no write access to local " .. local_dir)
        else
          report()
        end
      end
      run_scp(args, desc, on_done, diagnose)
    end)
  end

  local target = to_scp_local(local_dir):gsub("/+$", "") .. "/" .. name
  -- vim.uv.fs_stat, not vim.fs.stat (0.12+ only)
  local stat = vim.uv.fs_stat(target)
  if stat then
    ask_overwrite("nvim-scp: overwrite local " .. target .. "?", start)
  else
    start()
  end
end

return M
