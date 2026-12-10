class Drmh extends ComicSource {
    name = "大人漫画"
    key = "drmh"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/drmh.js"
    account = null
    baseUrl = "https://drmh3.com"

    async document(path) {
        let res = await Network.get(this.baseUrl + path, {Referer: this.baseUrl + "/"})
        if (res.status !== 200) throw "drmh HTTP " + res.status
        if (typeof res.body !== "string" || !/<\/html>\s*$/i.test(res.body)) throw "Incomplete HTML response"
        return new HtmlDocument(res.body)
    }

    node(document, selector) {
        let node = document.querySelectorAll(selector)[0]
        if (!node) throw "Missing node: " + selector
        return node
    }

    text(document, selector) {
        let text = this.node(document, selector).text.trim()
        if (!text) throw "Empty node: " + selector
        return text
    }

    path(url) {
        if (typeof url !== "string" || /[\s\\]/.test(url)) throw "Invalid source URL"
        if (url.startsWith(this.baseUrl + "/")) url = url.slice(this.baseUrl.length)
        if (!url.startsWith("/") || url.startsWith("//")) throw "Foreign source URL"
        return url
    }

    target(url, id, ep) {
        let path = this.path(url)
        let match = (ep === undefined ? /^\/comics-reading\/(\d+)\.html$/ : /^\/comics-reading\/(\d+)\/([a-zA-Z]{20})\.html$/).exec(path)
        if (!match) throw "Invalid comic or chapter URL"
        let comic = match[1]
        let chapter = match[2]
        if ((id !== undefined && comic !== id) || (ep !== undefined && ep !== "" && chapter !== ep)) throw "Comic or chapter identity mismatch"
        return {id: comic, ep: chapter, path: path}
    }

    imageUrl(url, id, ep) {
        if (typeof url !== "string" || /[\s\\]/.test(url) || /(?:^|\/)\.\.?(?:\/|$)/.test(url) ||
            !/^https:\/\/(?:(?:p\d+p?\.)18rouman\.vip|drmh3\.com)\/manga_pics\/+[a-zA-Z0-9_/-]+\.(?:webp|jpg|png)$/.test(url)) throw "Invalid image URL"

        return url
    }

    canonical(document, path) {
        let canonical = document.querySelectorAll('link[rel="canonical"]')
        if (canonical.length !== 1 || this.path(canonical[0].attributes.href) !== path) throw "Canonical identity mismatch"
    }

    cards(document) {
        let comics = new Map()
        for (let link of document.querySelectorAll("a.hl-br-thumb[data-original], a.hl-item-thumb[data-original]")) {
            let id = this.target(link.attributes.href).id
            let title = link.attributes.title
            if (!title || !title.trim()) throw "Missing card title"
            comics.set(id, {id: id, title: title.trim(), cover: this.imageUrl(link.attributes["data-original"])})
        }
        return [...comics.values()]
    }

    nextPage(url, keyword) {
        let path = this.path(url)
        let match = path.match(/^\/comics-searching\/([^/]+)\/page\/(\d+)$/)
        if (!match || decodeURIComponent(match[1]) !== keyword) throw "Search identity mismatch"
        return Number(match[2])
    }

    more(document, selector, keyword, page) {
        let more = false
        for (let link of document.querySelectorAll(selector)) {
            if (link.attributes.href === "#") continue
            let next = this.nextPage(link.attributes.href, keyword)
            if (!Number.isInteger(next) || next < 1) throw "Invalid search page"
            if (next > page) more = true
        }
        return more
    }

    explore = [{title: "大人漫画", type: "singlePageWithMultiPart", load: async () => {
        let comics = this.cards(await this.document("/"))
        if (!comics.length) throw "Missing home list"
        return {"推荐": comics}
    }}]

    search = {optionList: [], load: async (keyword, options, page) => {
        if (typeof keyword !== "string" || !Number.isInteger(page) || page < 1) throw "Invalid search input"
        let document = await this.document("/comics-searching/" + encodeURIComponent(keyword) + "/page/" + page)
        let comics = this.cards(document)
        if (this.text(document, ".hl-rb-title h1") !== "搜索结果：" + keyword) throw "Search identity mismatch"
        let count = Number(this.text(document, ".hl-rb-total .hl-total"))
        let pages = this.text(document, ".hl-page-total").match(/^(\d+)\s*\/\s*(\d+)页$/)
        if (!Number.isInteger(count) || !pages || Number(pages[1]) !== page || (count > 0 && (!comics.length || Number(pages[2]) < page))) throw "Invalid search pagination"
        if (!comics.length) {
            if (count !== 0 || Number(pages[2]) !== 0) throw "Missing search cards"
            return {comics: [], maxPage: page}
        }
        let more = this.more(document, ".hl-page-wrap a[href]", keyword, page)
        if (more !== (Number(pages[2]) > page)) throw "Incomplete search pagination"
        return {comics: comics, maxPage: Number(pages[2])}
    }}

    comic = {
        loadInfo: async id => {
            if (typeof id !== "string" || !/^\d+$/.test(id)) throw "Invalid comic ID"
            let path = "/comics-reading/" + id + ".html"
            let document = await this.document(path)
            this.canonical(document, path)
            let title = this.text(document, ".hl-dc-title")
            let cover = this.imageUrl(this.node(document, ".hl-dc-pic .hl-item-thumb").attributes["data-original"], id)
            let chapters = new Map(), paths = {}
            let links = document.querySelectorAll("#hl-plays-list a")
            for (let link of links) {
                let target = this.target(link.attributes.href, id, "")
                let name = (link.attributes.title || "").trim()
                if (!name || chapters.has(target.ep)) throw "Invalid chapter directory"
                chapters.set(target.ep, name)
                paths[target.ep] = target.path
            }
            if (!chapters.size) throw "Missing chapter directory"
            let description = document.querySelectorAll(".blurb")[0]
            let info = {title: title, cover: cover, description: description ? description.text.trim() : "",
                tags: {}, chapters: chapters, chaptersComplete: true}
            this.saveData("directory_" + id, {title: title, chapters: Object.fromEntries(chapters), paths: paths})
            return info
        },
        loadEp: async (id, ep) => {
            if (typeof id !== "string" || !/^\d+$/.test(id) || typeof ep !== "string" || !/^[a-zA-Z]{20}$/.test(ep)) throw "Invalid chapter ID"
            let directory = this.loadData("directory_" + id)
            if (!directory || !directory.paths || !Object.prototype.hasOwnProperty.call(directory.paths, ep)) {
                await this.comic.loadInfo(id)
                directory = this.loadData("directory_" + id)
            }
            if (!directory || !Object.prototype.hasOwnProperty.call(directory.paths, ep)) throw "Unknown chapter"
            let path = this.target(directory.paths[ep], id, ep).path
            let document = await this.document(path)
            this.canonical(document, path)
            if (this.text(document, "center h1").replace(/^《|》$/g, "") !== directory.title ||
                this.text(document, "center h2") !== directory.chapters[ep]) throw "Reader title mismatch"
            let images = [], seen = new Set()
            // Read the complete static container; do not follow next-chapter links.
            for (let node of document.querySelectorAll("center > div > img.lazy.hl-lazy")) {
                let url = this.imageUrl(node.attributes["data-original"], id, ep)
                if (seen.has(url)) throw "Repeated chapter image"
                seen.add(url)
                images.push(url)
            }
            if (!images.length) throw "Missing chapter images"
            return {images: images}
        },
        onThumbnailLoad: url => {
            this.imageUrl(url)
            return {headers: {Referer: this.baseUrl + "/"}}
        },
        onImageLoad: (url, id, ep) => {
            this.imageUrl(url, id, ep)
            return {headers: {Referer: this.baseUrl + "/"}}
        }
    }
}
