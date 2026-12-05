const sauceNaoResultsHtml = '''
<!doctype html><html><head><title>SauceNAO Results</title></head><body>
<div class="result"><table class="resulttable"><tr>
<td class="resultimage"><img data-src="//saucenao.com/thumb/test.jpg"></td>
<td><div class="resultmatchinfo"><div class="resultsimilarityinfo">94.52%</div>
<a href="lookup.php?db=18&id=123">lookup</a></div>
<div class="resulttitle"><strong>Fixture Gallery</strong><br>Author</div>
<div class="resultcontentcolumn">Source: <a href="https://nhentai.net/g/123/">NH</a>
<a href="https://nhentai.net/g/123/">duplicate</a>
<a href="//e-hentai.org/g/123/token/">EH</a>
<a href="javascript:alert(1)">bad</a><a href="data:text/html,test">bad</a>
</div></td></tr></table></div>
<table class="resulttable"><tr><td class="resultimage">
<img src="images/static/hidden.png"></td><td>
<div class="resultsimilarityinfo">80%</div><div class="resulttitle">Hidden match</div>
<div class="resultcontentcolumn"><a href="https://hitomi.la/galleries/456.html">Hitomi</a></div>
</td></tr></table>
<table class="resulttable"><tr><td><div class="resulttitle">Text-only match</div>
<div class="resultcontentcolumn"><a href="/source/789">Source</a></div>
</td></tr></table></body></html>
''';

const sauceNaoEmptyHtml = '''
<!doctype html><html><head><title>SauceNAO Results</title></head><body>
<form action="search.php"><input name="url"></form>
<div id="noresults">No results found.</div></body></html>
''';
