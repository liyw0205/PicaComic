class Abamh extends ComicSource {
    name = "阿吧漫画"
    key = "abamh"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/abamh.js"
    account = null
    baseUrl = "https://www.abamhc4.click"

    async document(path) {
        let res = await Network.get(this.baseUrl + path, {Referer: this.baseUrl + "/"})
        if (res.status !== 200) throw "abamh HTTP " + res.status
        if (typeof res.body !== "string" || !/<\/html>\s*$/i.test(res.body)) throw "Incomplete HTML response"
        return new HtmlDocument(res.body)
    }

    node(document, selector) {
        let nodes = document.querySelectorAll(selector)
        if (nodes.length !== 1) throw "Missing or ambiguous node: " + selector
        return nodes[0]
    }

    text(document, selector) {
        let value = this.node(document, selector).text.trim()
        if (!value) throw "Empty node: " + selector
        return value
    }

    path(url) {
        if (typeof url !== "string" || /[\s\\]/.test(url)) throw "Invalid source URL"
        if (url.startsWith(this.baseUrl + "/")) url = url.slice(this.baseUrl.length)
        if (!url.startsWith("/") || url.startsWith("//")) throw "Foreign source URL"
        return url
    }

    target(url, ep) {
        let path = this.path(url)
        let match = (ep === undefined ? /^\/book\/(\d+)$/ : /^\/chapter\/(\d+)$/).exec(path)
        if (!match || (ep !== undefined && ep !== "" && match[1] !== ep)) throw "Comic or chapter identity mismatch"
        return {id: match[1], path: path}
    }

    canonical(document, path) {
        let url = this.node(document, 'link[rel="canonical"]').attributes.href
        // The current site deliberately retains its old canonical domain; never request it.
        if (typeof url === "string" && url.startsWith("https://www.abamh.com/")) url = url.slice("https://www.abamh.com".length)
        if (this.path(url) !== path) throw "Canonical identity mismatch"
    }

    coverUrl(url) {
        if (typeof url !== "string" || /[\s\\]/.test(url)) throw "Invalid cover URL"
        let bridge = /^https:\/\/cover\.aabamh\.com\/covBridge\.php\?url=([^&]+)$/.exec(url)
        if (bridge) {
            let raw = decodeURIComponent(bridge[1])
            if (/[\s\\]/.test(raw)) throw "Invalid inner cover URL"
            let match = /^https:\/\/(?:imgs\.34img\.(?:cc|com)|img\.ozv\.me)(\/(?:[a-zA-Z0-9_-]+\/)+[a-zA-Z0-9_-]+\.(?:jpg|png|webp))$/.exec(raw)
            if (!match) throw "Invalid inner cover URL"
            // Match the site's current R2 fallback, not the timing-out legacy cover bridge.
            url = "https://stcov.aabamh.com/cover" + match[1]
        }
        if (!/^https:\/\/stcov\.aabamh\.com\/cover\/(?:[a-zA-Z0-9_-]+\/)+[a-zA-Z0-9_-]+\.(?:jpg|png|webp)$/.test(url)) throw "Invalid cover CDN URL"
        return url
    }

    imageUrl(url) {
        if (typeof url !== "string" || /[\s\\]/.test(url)) throw "Invalid image URL"
        let match = /^https:\/\/cfpic\.se8manhua\.club\/imgBridge2024\.php\?url=([^&]+)$/.exec(url)
        if (!match) throw "Invalid reader bridge URL"
        let raw = decodeURIComponent(match[1])
        if (/[\s\\]/.test(raw) || !/^https:\/\/aimgs\.34img\.cc\/(?:[a-zA-Z0-9_-]+\/)+[a-zA-Z0-9_-]+\.jpg$/.test(raw)) throw "Invalid reader bridge URL"
        return url
    }

    cards(document) {
        let comics = new Map()
        for (let card of document.querySelectorAll(".mh-item")) {
            let link = this.node(card, "h2.title a")
            let id = this.target(link.attributes.href).id
            let cover = this.coverUrl(this.node(card, ".mh-cover").attributes["data-original"])
            comics.set(id, {id: id, title: this.text(card, "h2.title a"), cover: cover})
        }
        return [...comics.values()]
    }

    readerPage(url, ep) {
        let match = /^\/chapter\/(\d+)\/?\?(.+)$/.exec(this.path(url))
        if (!match || match[1] !== ep) throw "Pagination chapter mismatch"
        let params = new Map()
        for (let part of match[2].split("&")) {
            let pair = part.split("=")
            if (pair.length !== 2 || !["page", "id"].includes(pair[0]) || params.has(pair[0])) throw "Invalid reader query"
            params.set(pair[0], pair[1])
        }
        if (params.size !== 2 || params.get("id") !== ep || !/^[1-9]\d*$/.test(params.get("page"))) throw "Pagination identity mismatch"
        return Number(params.get("page"))
    }

    explore = [{title: "阿吧漫画", type: "singlePageWithMultiPart", load: async () => {
        let comics = this.cards(await this.document("/"))
        if (!comics.length) throw "Missing home list"
        return {"推荐": comics}
    }}]

    search = {optionList: [], load: async (keyword, options, page) => {
        if (typeof keyword !== "string" || !Number.isInteger(page) || page < 1) throw "Invalid search input"
        // The current search ignores page=2; expose its actual single result page only.
        if (page > 1) return {comics: [], maxPage: 1}
        let document = await this.document("/search?keyword=" + encodeURIComponent(keyword))
        this.node(document, ".box-body .mh-list")
        this.node(document, "#txtKeywords")
        if (document.querySelectorAll('.box-body a[href*="page="]').length) throw "Unexpected search pagination"
        return {comics: this.cards(document), maxPage: 1}
    }}

    comic = {
        loadInfo: async id => {
            if (typeof id !== "string" || /\s/.test(id) || !/^[1-9]\d*$/.test(id)) throw "Invalid comic ID"
            let path = "/book/" + id
            let document = await this.document(path)
            this.canonical(document, path)
            let title = this.text(document, ".banner_detail_form .info h1")
            let cover = this.coverUrl(this.node(document, ".banner_detail_form .cover img").attributes["data-original"])
            let chapters = new Map(), paths = {}
            for (let link of document.querySelectorAll("#detail-list-select a")) {
                let target = this.target(link.attributes.href, ""), name = link.text.trim()
                if (!name || chapters.has(target.id)) throw "Invalid chapter directory"
                chapters.set(target.id, name)
                paths[target.id] = target.path
            }
            if (!chapters.size) throw "Missing chapter directory"
            let description = document.querySelectorAll(".banner_detail_form .info .content")[0]
            this.saveData("directory_" + id, {title: title, chapters: Object.fromEntries(chapters), paths: paths})
            return {title: title, cover: cover, description: description ? description.text.trim() : "", tags: {}, chapters: chapters, chaptersComplete: true}
        },
        loadEp: async (id, ep) => {
            if (typeof id !== "string" || /\s/.test(id) || !/^[1-9]\d*$/.test(id) || typeof ep !== "string" || /\s/.test(ep) || !/^[1-9]\d*$/.test(ep)) throw "Invalid chapter ID"
            let directory = this.loadData("directory_" + id)
            if (!directory || !directory.paths || !Object.prototype.hasOwnProperty.call(directory.paths, ep)) {
                await this.comic.loadInfo(id)
                directory = this.loadData("directory_" + id)
            }
            if (!directory || !Object.prototype.hasOwnProperty.call(directory.paths, ep)) throw "Unknown chapter"
            let path = this.target(directory.paths[ep], ep).path, images = [], seen = new Set(), page = 1
            while (true) {
                if (page > 100) throw "Too many chapter pages"
                let requestPath = path + (page === 1 ? "" : "?page=" + page + "&id=" + ep)
                let document = await this.document(requestPath)
                this.canonical(document, requestPath)
                let book = this.node(document, "a.comic-name")
                if (this.target(book.attributes.href).id !== id || book.text.trim() !== directory.title ||
                    this.text(document, "h1.title") !== directory.title + " " + directory.chapters[ep]) throw "Reader identity mismatch"
                let nodes = document.querySelectorAll(".comiclist img.lazy")
                if (!nodes.length) throw "Missing chapter images or restricted chapter"
                for (let node of nodes) {
                    let url = this.imageUrl(node.attributes["data-original"])
                    if (seen.has(url)) throw "Repeated reader image or page"
                    seen.add(url)
                    images.push(url)
                }
                let previous = document.querySelectorAll("#prevPage")
                if ((page === 1 && previous.length) || (page > 1 && (previous.length !== 1 || this.readerPage(previous[0].attributes.href, ep) !== page - 1))) throw "Reader page mismatch"
                let controls = document.querySelectorAll(".fanye a").filter(n => n.text.trim() === "下一页")
                if (controls.length !== 1) throw "Missing or ambiguous next-page control"
                let next = controls[0].attributes.href
                if (!next) break
                if (controls[0].attributes.id !== "nextPage" || this.readerPage(next, ep) !== page + 1) throw "Skipped or repeated reader page"
                page++
            }
            return {images: images}
        },
        onThumbnailLoad: url => ({url: this.coverUrl(url), headers: {Referer: this.baseUrl + "/"}}),
        onImageLoad: (url, id, ep) => {
            this.imageUrl(url)
            return {headers: {Referer: this.baseUrl + "/"}}
        }
    }
}
