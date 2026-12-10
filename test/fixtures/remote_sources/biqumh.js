class Biqumh extends ComicSource {
    name = "笔趣漫画"
    key = "biqumh"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/biqumh.js"
    account = null
    baseUrl = "https://www.biqumh.com"
    searchState = null

    async request(path, referer) {
        let res = await Network.get(this.baseUrl + path, {Referer: referer || this.baseUrl + "/"})
        if (res.status !== 200) throw "Biqumh HTTP " + res.status
        return res.body
    }

    target(url, chapter) {
        if (typeof url !== "string") throw "Missing Biqumh URL"
        let path = url.replace(/^(?:https?:)?\/\/www\.biqumh\.com(?=\/)/, "")
        let match = path.match(chapter ? /^\/index\.php\/chapter\/(\d+)$/ : /^\/index\.php\/comic\/([a-zA-Z0-9_-]+)$/)
        if (!match) throw "Invalid Biqumh URL"
        return match[1]
    }

    imageUrl(url) {
        if (typeof url !== "string" || !/^https?:\/\/(?:[a-zA-Z0-9-]+\.)*(?:baozimh\.com|mkzcdn\.com|biqumh\.com)\//.test(url) || /[\r\n]/.test(url)) throw "Invalid Biqumh image URL"
        return url
    }

    text(node, selector) {
        let found = node.querySelectorAll(selector)[0]
        if (!found || !found.text.trim()) throw "Missing Biqumh node: " + selector
        return found.text.trim()
    }

    explore = [{title: "笔趣漫画", type: "singlePageWithMultiPart", load: async () => {
        let document = new HtmlDocument(await this.request("/"))
        let comics = new Map()
        for (let link of document.querySelectorAll('a[href^="/index.php/comic/"]')) {
            let image = link.querySelectorAll("img")[0]
            if (!image) continue
            let id = this.target(link.attributes.href, false), title = image.attributes.alt
            if (!title || !title.trim()) throw "Missing Biqumh home title"
            comics.set(id, {id: id, title: title.trim(), cover: this.imageUrl(image.attributes["data-src"] || image.attributes.src)})
        }
        if (!comics.size) throw "Missing Biqumh home list"
        return {"推荐": [...comics.values()]}
    }}]

    search = {optionList: [], load: async (keyword, options, page) => {
        if (!Number.isInteger(page) || page < 1) throw "Invalid Biqumh search page"
        // HTML ignores page; the site's load-more API needs a search Referer.
        let query = "key=" + encodeURIComponent(keyword)
        let json = JSON.parse(await this.request("/index.php/api/data/comic?" + query + "&page=" + page,
            this.baseUrl + "/index.php/search?" + query))
        if (json.code !== 1 || !Array.isArray(json.data)) throw "Biqumh search API error"
        let comics = json.data.map(c => {
            if (!c.name || typeof c.name !== "string") throw "Invalid Biqumh search item"
            return {id: this.target(c.url, false), title: c.name.trim(), cover: this.imageUrl(c.pic), subTitle: c.author || ""}
        })
        let unique = new Map()
        for (let comic of comics) if (!unique.has(comic.id)) unique.set(comic.id, comic)
        let state = this.searchState
        if (!state || state.keyword !== keyword || page !== state.page + 1) state = {keyword: keyword, page: 0, ids: new Set()}
        let result = [...unique.values()].filter(c => !state.ids.has(c.id))
        result.forEach(c => state.ids.add(c.id))
        state.page = page
        this.searchState = state
        return {comics: result, maxPage: comics.length < 10 ? page : null}
    }}

    comic = {
        loadInfo: async id => {
            if (!/^[a-zA-Z0-9_-]+$/.test(id)) throw "Invalid Biqumh comic ID"
            let document = new HtmlDocument(await this.request("/index.php/comic/" + id))
            let background = document.querySelectorAll(".comic-info-box .box-back")[0]
            let cover = background && (background.attributes.style || "").match(/background-image:\s*url\(\s*['"]([^'"]+)['"]\s*\)/)
            if (!cover) throw "Missing Biqumh detail cover"
            let chapters = new Map(), access = {}
            for (let row of document.querySelectorAll(".catalog-list .chapter-item").reverse()) {
                let link = row.querySelectorAll("a[href]")[0]
                if (!link || !link.text.trim()) throw "Missing Biqumh chapter"
                let ep = this.target(link.attributes.href, true)
                if (chapters.has(ep)) throw "Duplicate Biqumh chapter"
                let paid = row.querySelectorAll(".i-dt-lock").length > 0
                chapters.set(ep, link.text.trim() + (paid ? " [付费]" : ""))
                access[ep] = !paid
            }
            if (!chapters.size) throw "Missing Biqumh directory"
            let title = this.text(document, "h1.comic-name")
            let info = {title: title, cover: this.imageUrl(cover[1]),
                description: this.text(document, ".comic-intro"),
                tags: {"作者": [this.text(document, ".comic-info .au-name").replace(/^作者[：:]\s*/, "")]},
                chapters: chapters, chaptersComplete: true}
            this.saveData("access_" + id, access)
            return info
        },
        loadEp: async (id, ep) => {
            if (!/^[a-zA-Z0-9_-]+$/.test(id) || !/^\d+$/.test(ep)) throw "Invalid Biqumh chapter ID"
            let access = this.loadData("access_" + id)
            if (!access || access[ep] === undefined) {
                await this.comic.loadInfo(id)
                access = this.loadData("access_" + id)
            }
            if (access[ep] === undefined) throw "Unknown Biqumh chapter"
            if (!access[ep]) throw "Biqumh chapter requires paid access"
            let document = new HtmlDocument(await this.request("/index.php/chapter/" + ep))
            let back = document.querySelectorAll("a.back-btn[href]")[0]
            if (!back || this.target(back.attributes.href, false) !== id) throw "Biqumh reader identity mismatch"
            let scripts = document.querySelectorAll("script").map(n => n.text).join("\n")
            let calls = [...scripts.matchAll(/\bcomic\.read\(\s*\d+\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)/g)]
            if (calls.length !== 1 || calls[0][1] !== ep) throw "Biqumh chapter identity mismatch"
            if (Number(calls[0][2]) > 0 || Number(calls[0][3]) > 0) throw "Biqumh chapter requires paid access"
            let total = Number(this.text(document, ".comic-a"))
            let images = document.querySelectorAll(".comic-list li.comic-page").map((row, i) => {
                let image = row.querySelectorAll("img")[0]
                if (Number(row.attributes["data-index"]) !== i + 1 || !image) throw "Biqumh image index mismatch"
                return this.imageUrl(image.attributes["data-src"] || image.attributes.src)
            })
            if (!Number.isInteger(total) || total < 1 || images.length !== total || new Set(images).size !== total) throw "Incomplete Biqumh chapter images"
            return {images: images}
        },
        onThumbnailLoad: url => {
            this.imageUrl(url)
            return {headers: {Referer: this.baseUrl + "/"}}
        },
        onImageLoad: url => {
            this.imageUrl(url)
            return {headers: {Referer: this.baseUrl + "/"}}
        }
    }
}
