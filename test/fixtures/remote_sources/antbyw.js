class Antbyw extends ComicSource {
    name = "漫画搬运"
    key = "antbyw"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/antbyw.js"
    account = null
    baseUrl = "https://www.antbyw.com"

    async document(path) {
        let res = await Network.get(this.baseUrl + path, {Referer: this.baseUrl + "/"})
        if (res.status !== 200) throw "Antbyw HTTP " + res.status
        return new HtmlDocument(res.body)
    }

    target(url, action, id, ep) {
        if (typeof url !== "string") throw "Missing Antbyw URL"
        let path = url.replace(/^(?:https?:)?\/\/www\.antbyw\.com(?=\/)/, "").replace(/^\.\//, "/")
        if (!/^\/plugin\.php\?[a-zA-Z0-9_%&=.-]+$/.test(path)) throw "Invalid Antbyw URL"
        let params = new Map()
        for (let part of path.split("?")[1].split("&")) {
            let pair = part.split("=")
            if (pair.length !== 2 || params.has(pair[0])) throw "Invalid Antbyw query"
            params.set(pair[0], decodeURIComponent(pair[1]))
        }
        let comic = params.get("kuid"), chapter = params.get("zjid"), page = Number(params.get("page") || 1)
        if (params.get("id") !== "jameson_manhua" || params.get("a") !== action ||
            (params.has("c") && params.get("c") !== "index") || !/^\d+$/.test(comic) ||
            (id && comic !== id) || (action === "read" && (!/^\d+$/.test(chapter) || (ep && chapter !== ep))) ||
            !Number.isInteger(page) || page < 1 || page > 200) throw "Antbyw identity mismatch"
        return {id: comic, ep: chapter, page: page, path: path}
    }

    imageUrl(url) {
        if (typeof url !== "string" || !/^https:\/\/(?:[a-zA-Z0-9-]+\.)*antbyw\.com\//.test(url) || /[\r\n]/.test(url)) throw "Invalid Antbyw image URL"
        return url
    }

    text(node, selector) {
        let found = node.querySelectorAll(selector)[0]
        if (!found || !found.text.trim()) throw "Missing Antbyw node: " + selector
        return found.text.trim()
    }

    cards(document) {
        let comics = new Map()
        for (let card of document.querySelectorAll(".uk-card")) {
            let link = card.querySelectorAll(".uk-card-media-top a[href]")[0]
            let image = card.querySelectorAll(".uk-card-media-top img")[0]
            if (!link || !image) throw "Missing Antbyw card"
            let id = this.target(link.attributes.href, "bofang").id
            comics.set(id, {id: id, title: this.text(card, "p a"), cover: this.imageUrl(image.attributes.src)})
        }
        return [...comics.values()]
    }

    explore = [{title: "漫画搬运", type: "singlePageWithMultiPart", load: async () => {
        let comics = this.cards(await this.document("/"))
        if (!comics.length) throw "Missing Antbyw home list"
        return {"推荐": comics}
    }}]

    search = {optionList: [], load: async (keyword, options, page) => {
        if (!Number.isInteger(page) || page < 1) throw "Invalid Antbyw search page"
        let document = await this.document("/plugin.php?id=jameson_manhua&a=search&c=index&keyword=" + encodeURIComponent(keyword) + "&page=" + page)
        let comics = this.cards(document)
        if (!document.querySelectorAll(".pg").length) {
            let empty = document.querySelectorAll(".rootcate .uk-width-expand > .uk-alert-danger")[0]
            if (comics.length || !empty || empty.text.trim() !== "暂无记录") throw "Missing Antbyw search pagination"
            return {comics: [], maxPage: page}
        }
        let more = document.querySelectorAll(".pg a[href]").some(a => {
            let match = a.attributes.href.match(/[?&]page=(\d+)(?:&|$)/)
            return match && Number(match[1]) > page
        })
        return {comics: comics, maxPage: more ? null : page}
    }}

    comic = {
        loadInfo: async id => {
            if (!/^\d+$/.test(id)) throw "Invalid Antbyw comic ID"
            let document = await this.document("/plugin.php?id=jameson_manhua&c=index&a=bofang&kuid=" + id)
            let cover = document.querySelectorAll(".uk-grid-collapse > .uk-width-medium img")[0]
            if (!cover) throw "Missing Antbyw detail cover"
            let chapters = new Map(), paths = {}, group = ""
            for (let node of document.querySelectorAll("h3.uk-alert-warning, ul.uk-switcher")) {
                if ((node.attributes.class || "").includes("uk-alert-warning")) {
                    group = node.text.trim()
                    continue
                }
                // Keep section order and put older episodes first within each section.
                for (let link of node.querySelectorAll("a.zj-container").reverse()) {
                    let target = this.target(link.attributes.href, "read", id)
                    if (target.page !== 1 || chapters.has(target.ep) || !link.text.trim()) throw "Invalid Antbyw directory"
                    chapters.set(target.ep, (group ? group + " / " : "") + link.text.trim())
                    paths[target.ep] = target.path
                }
            }
            if (!chapters.size) throw "Missing Antbyw directory"
            let title = this.text(document, "ul.uk-switcher h3.uk-heading-line")
            let info = {title: title, cover: this.imageUrl(cover.attributes.src),
                description: this.text(document, "ul.uk-switcher .uk-alert"),
                tags: {"类型": document.querySelectorAll("ul.uk-switcher a.uk-label").map(a => a.text.trim())},
                chapters: chapters, chaptersComplete: true}
            this.saveData("paths_" + id, paths)
            return info
        },
        loadEp: async (id, ep) => {
            if (!/^\d+$/.test(id) || !/^\d+$/.test(ep)) throw "Invalid Antbyw chapter ID"
            let paths = this.loadData("paths_" + id)
            if (!paths || !paths[ep]) {
                await this.comic.loadInfo(id)
                paths = this.loadData("paths_" + id)
            }
            if (!paths[ep]) throw "Unknown Antbyw chapter"
            let path = this.target(paths[ep], "read", id, ep).path
            let images = [], seen = new Set(), total = null, pages = null
            for (let page = 1; page <= 200; page++) {
                let document = await this.document(path)
                let back = document.querySelectorAll('a[href*="a=bofang"]')
                if (!back.some(a => this.target(a.attributes.href, "bofang", id).id === id)) throw "Antbyw reader identity mismatch"
                let count = document.querySelectorAll(".uk-badge").map(n => n.text.match(/本章\s*(\d+)\s*图/)).find(Boolean)
                if (!count || Number(count[1]) < 1 || (total !== null && Number(count[1]) !== total)) throw "Invalid Antbyw image count"
                total = Number(count[1])
                let pagination = document.querySelectorAll(".pg span[title]").map(n => n.attributes.title.match(/共\s*(\d+)\s*页/)).find(Boolean)
                let pageCount = pagination ? Number(pagination[1]) : 1
                if (pageCount < page || pageCount > 200 || (pages !== null && pageCount !== pages)) throw "Invalid Antbyw pagination count"
                pages = pageCount
                if (pages > 1 && Number(this.text(document, ".pg strong")) !== page) throw "Antbyw current page mismatch"
                let scripts = document.querySelectorAll("script").map(n => n.text).join("\n")
                // Parse only the JSON array, never run the site's scripts.
                let arrays = [...scripts.matchAll(/\blet\s+urls\s*=\s*(\[(?:\s*"(?:[^"\\]|\\.)*"\s*,?)*\s*\])\s*;/g)]
                if (arrays.length !== 1) throw "Missing Antbyw image JSON"
                let current = JSON.parse(arrays[0][1])
                if (!current.length) throw "Missing Antbyw images"
                for (let image of current) {
                    image = this.imageUrl(image)
                    if (seen.has(image)) throw "Repeated Antbyw page images"
                    seen.add(image)
                    images.push(image)
                }
                let next = document.querySelectorAll(".pg a.nxt[href]")
                if (page === pages) {
                    if (next.length || images.length !== total) throw "Incomplete Antbyw chapter images"
                    return {images: images}
                }
                if (next.length !== 1) throw "Missing Antbyw next page"
                let target = this.target(next[0].attributes.href, "read", id, ep)
                if (target.page !== page + 1) throw "Antbyw next page mismatch"
                path = target.path
            }
            throw "Antbyw chapter pagination limit exceeded"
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
