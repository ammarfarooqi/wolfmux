// Drive the Search control in both layouts of the shared Map navigation.
async function openMapSearch(page) {
  const more = page.getByRole('button', { name: 'More', exact: true });
  const search = page.getByRole('button', { name: 'Search', exact: true });
  await more.waitFor();
  if (await search.isVisible()) {
    await search.click();
  } else {
    await more.click();
    await page.getByRole('menuitem', { name: 'Search', exact: true }).click();
  }
  return page.getByRole('dialog', { name: 'Search' });
}

async function selectMapAgent(page, role, { team, trusted = true } = {}) {
  const search = await openMapSearch(page);
  await search.getByRole('searchbox').fill(team ?? role);
  const result = search.locator('.map-search-jump')
    .filter({ has: page.getByText(team ?? role, { exact: true }) }).first();
  if (team) {
    await result.click();
    const roster = page.getByRole('region', { name: team, exact: true });
    await roster.getByRole('button', { name: new RegExp(`^${role}\\b`) }).click();
  } else if (trusted) await result.click();
  else await result.dispatchEvent('click');
}

module.exports = { openMapSearch, selectMapAgent };
