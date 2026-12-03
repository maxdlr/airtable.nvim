if vim.g.loaded_airtable then
	return
end
vim.g.loaded_airtable = true

vim.api.nvim_create_user_command("Airtable", function(opts)
	require("airtable").open(opts.args ~= "" and opts.args or nil)
end, {
	nargs = "?",
	desc = "Open Airtable records picker (optionally with a picker name)",
	complete = function()
		return require("airtable").picker_names()
	end,
})

vim.api.nvim_create_user_command("AirtableMenu", function()
	require("airtable").menu()
end, {
	desc = "Airtable launcher: every picker, then Resume",
})

vim.api.nvim_create_user_command("AirtableResume", function()
	require("airtable").resume()
end, {
	desc = "Reopen the last viewed Airtable record, or the default picker if none",
})
