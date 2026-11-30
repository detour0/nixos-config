local v = vim

-- Agent task worktrees: ~/workspace/.worktrees/<task>/<repo> (rules in ~/workspace/home/AGENTS.md)
local root = v.fs.normalize("~/workspace/.worktrees")

-- Starts git at once; the returned function waits for it and gives its output ("" on failure)
local function git(dir, args)
	local job = v.system(v.list_extend({ "git", "-C", dir }, args), { text = true })
	return function()
		local out = job:wait()
		return out.code == 0 and v.trim(out.stdout) or ""
	end
end

local function count(lines)
	return lines == "" and 0 or #v.split(lines, "\n")
end

-- Where the task branch left origin/main (tasks start there; the local main lags behind). The working tree
-- against it is everything the task changed, committed or not, without what other sessions merged since.
local function base(dir)
	local sha = git(dir, { "merge-base", "origin/main", "HEAD" })()
	return sha ~= "" and sha or "HEAD"
end

local function items()
	-- Start every worktree's git calls first, so they run side by side
	local jobs = {}
	for _, dir in ipairs(v.fn.glob(root .. "/*/*", false, true)) do
		if v.uv.fs_stat(dir .. "/.git") then
			jobs[#jobs + 1] = {
				dir = dir,
				status = git(dir, { "status", "--short" }),
				log = git(dir, { "log", "--oneline", "origin/main..HEAD" }),
				stat = git(dir, { "diff", "--stat", "--merge-base", "origin/main" }),
			}
		end
	end
	local list = {}
	for _, job in ipairs(jobs) do
		local task, repo = job.dir:match("([^/]+)/([^/]+)$")
		local status, log, stat = job.status(), job.log(), job.stat()
		list[#list + 1] = {
			text = task .. " " .. repo,
			task = task,
			repo = repo,
			dir = job.dir,
			changed = count(status),
			commits = count(log),
			preview = {
				text = table.concat({
					"Uncommitted:",
					status ~= "" and status or "  none",
					"",
					"Commits since main:",
					log ~= "" and log or "  none",
					"",
					"Against main (merge base):",
					stat ~= "" and stat or "  no changes",
				}, "\n"),
				ft = "git",
			},
		}
	end
	return list
end

local function switch(picker, item)
	picker:close()
	if item then
		v.cmd.tcd(v.fn.fnameescape(item.dir))
	end
	return item
end

-- Enter: switch the tab to the worktree and open the task's diff. Without task commits that is the plain
-- index/working tree view, where - stages; diffview can't stage against a commit, so with commits it diffs
-- against the merge base.
local function review(picker, item)
	if switch(picker, item) then
		local rev = item.commits > 0 and " " .. base(item.dir) or ""
		v.cmd("DiffviewOpen -C=" .. v.fn.fnameescape(item.dir) .. rev)
	end
end

-- Ctrl+O: switch the tab to the worktree and pick a file in it
local function files(picker, item)
	if switch(picker, item) then
		Snacks.picker.files({ cwd = item.dir })
	end
end

local function pick()
	local list = items()
	if #list == 0 then
		v.notify("No worktrees in " .. root)
		return
	end
	Snacks.picker({
		title = "Worktrees",
		items = list,
		format = function(item)
			return {
				{ ("%-28s"):format(item.task), "Title" },
				{ ("%-16s"):format(item.repo), "Directory" },
				{ ("%d uncommitted, %d commits"):format(item.changed, item.commits), "Comment" },
			}
		end,
		preview = "preview",
		confirm = review,
		actions = { files = files },
		win = { input = { keys = { ["<C-o>"] = { "files", mode = { "n", "i" } } } } },
	})
end

-- Adds to the snacks.nvim spec in snacks.lua
return {
	"snacks.nvim",
	dev = true,
	keys = {
		{ "<leader>gw", pick, desc = "Review a task [W]orktree (Ctrl+O: its files)" },
	},
}
