class Wmanhua extends ComicSource {
    name = "W漫画"
    key = "wmanhua"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/wmanhua.js"
    account = null
    baseUrl = "https://www.wmanhua.com"

    async document(path) {
        let res = await Network.get(this.baseUrl + path, {Referer: this.baseUrl + "/"})
        if (res.status !== 200) throw "wmanhua HTTP " + res.status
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

    target(url, id, ep) {
        let path = this.path(url)
        let match = (ep === undefined ? /^\/comic\/(\d+)\.html$/ : /^\/chapter\/(\d+)-(\d+)\.html$/).exec(path)
        if (!match || (id !== undefined && match[1] !== id) || (ep !== undefined && ep !== "" && match[2] !== ep)) throw "Comic or chapter identity mismatch"
        return {id: match[1], ep: match[2], path: path}
    }

    canonical(document, path) {
        if (this.path(this.node(document, 'link[rel="canonical"]').attributes.href) !== path) throw "Canonical identity mismatch"
    }

    imageUrl(url) {
        if (typeof url !== "string" || /[\s\\]/.test(url) || !/^https:\/\/image4\.wmanhua\.com\/mh\/[a-f0-9]{32}\/(?:cover|[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}\/[1-9]\d*)\.webp$/.test(url)) throw "Invalid image URL"
        return url
    }

    cards(document, home) {
        let comics = new Map()
        for (let card of document.querySelectorAll(home ? ".comic-feature" : ".catalog .book")) {
            let link = home ? this.node(card, "h3 a") : card
            let id = this.target(link.attributes.href).id
            let title = this.text(card, home ? "h3 a" : "h3")
            let cover
            if (home) {
                if (this.target(this.node(card, ".comic-feature-cover").attributes.href).id !== id) throw "Cover comic mismatch"
                cover = this.node(card, ".comic-feature-cover img").attributes.src
            } else {
                let style = this.node(card, ".thumb").attributes.style || ""
                let match = /^\s*background-image:\s*url\('([^']+)'\)\s*;?\s*$/.exec(style)
                if (!match) throw "Invalid cover style"
                cover = match[1]
            }
            this.imageUrl(cover)
            if (!cover.endsWith("/cover.webp")) throw "Invalid cover URL"
            comics.set(id, {id: id, title: title, cover: cover})
        }
        return [...comics.values()]
    }

    searchPage(url, keyword) {
        let match = /^\/search\?(.+)$/.exec(this.path(url))
        if (!match) throw "Invalid search link"
        let params = new Map()
        for (let part of match[1].split("&")) {
            let pair = part.split("=")
            if (pair.length !== 2 || !["query", "page"].includes(pair[0]) || params.has(pair[0])) throw "Invalid search query"
            params.set(pair[0], decodeURIComponent(pair[1].replace(/\+/g, " ")))
        }
        if (params.size !== 2 || params.get("query") !== keyword || !/^[1-9]\d*$/.test(params.get("page"))) throw "Search identity mismatch"
        return Number(params.get("page"))
    }

    explore = [{title: "W漫画", type: "singlePageWithMultiPart", load: async () => {
        let comics = this.cards(await this.document("/"), true)
        if (!comics.length) throw "Missing home list"
        return {"推荐": comics}
    }}]

    search = {optionList: [], load: async (keyword, options, page) => {
        if (typeof keyword !== "string" || !Number.isInteger(page) || page < 1) throw "Invalid search input"
        let document = await this.document("/search?query=" + encodeURIComponent(keyword) + "&page=" + page)
        if (this.text(document, ".filter-title h1") !== "搜索结果：" + keyword) throw "Search keyword mismatch"
        let count = /^共找到\s+(\d+)\s+部作品\s*\u00b7\s*第\s+(\d+)\s*\/\s*(\d+)\s+页$/.exec(this.text(document, ".filter-title span"))
        let pager = this.node(document, ".pager-input").attributes
        if (!count || Number(count[2]) !== page || Number(count[3]) < page || Number(pager.value) !== page || Number(pager.max) !== Number(count[3])) throw "Search page mismatch"
        let raw = document.querySelectorAll(".catalog .book")
        if (raw.length !== Number(count[1])) throw "Incomplete search results"
        let more = false
        for (let link of document.querySelectorAll(".pager a[href]")) {
            let next = this.searchPage(link.attributes.href, keyword)
            if (next > Number(count[3])) throw "Invalid search page"
            if (next > page) {
                if (next !== page + 1) throw "Skipped search page"
                more = true
            }
        }
        if (more !== (page < Number(count[3]))) throw "Missing search pagination"
        return {comics: this.cards(document, false), maxPage: Number(count[3])}
    }}

    comic = {
        loadInfo: async id => {
            if (typeof id !== "string" || /\s/.test(id) || !/^[1-9]\d*$/.test(id)) throw "Invalid comic ID"
            let path = "/comic/" + id + ".html"
            let document = await this.document(path)
            this.canonical(document, path)
            let title = this.text(document, ".profile-title h1")
            let cover = this.imageUrl(this.node(document, 'meta[property="og:image"]').attributes.content)
            if (!cover.endsWith("/cover.webp")) throw "Invalid cover URL"
            let count = /^共\s+(\d+)\s+话$/.exec(this.text(document, "#chapterCount"))
            if (!count || Number(count[1]) < 1) throw "Missing chapter count"
            // The HTML contains only the latest twelve chapters; the official POST returns all.
            let res = await Network.post(this.baseUrl + "/comic/" + id, {Referer: this.baseUrl + path})
            if (res.status !== 200) throw "wmanhua directory HTTP " + res.status
            let data = JSON.parse(res.body)
            if (!data || data.code !== 0 || !data.data || !Array.isArray(data.data.chapters) || data.data.chapters.length !== Number(count[1])) throw "Incomplete chapter directory"
            let chapters = new Map(), metadata = {}
            for (let chapter of data.data.chapters) {
                if (!chapter || !Number.isSafeInteger(chapter.id) || chapter.id < 1 || chapter.contentId !== Number(id) ||
                    typeof chapter.chapterName !== "string" || !chapter.chapterName.trim() || !Number.isSafeInteger(chapter.chapterNum) || chapter.chapterNum < 1 || chapter.chapterNum > 5000 ||
                    typeof chapter.chapterPath !== "string" || !/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(chapter.chapterPath)) throw "Invalid chapter metadata"
                let ep = String(chapter.id)
                if (chapters.has(ep)) throw "Repeated chapter ID"
                chapters.set(ep, chapter.chapterName.trim())
                metadata[ep] = {path: "/chapter/" + id + "-" + ep + ".html", count: chapter.chapterNum, imagePath: chapter.chapterPath}
            }
            let initial = document.querySelectorAll("#chaptersList a"), seen = new Set()
            if (!initial.length) throw "Missing initial chapters"
            for (let link of initial) {
                let ep = this.target(link.attributes.href, id, "").ep
                if (seen.has(ep) || !chapters.has(ep) || chapters.get(ep) !== link.text.trim()) throw "Directory identity mismatch"
                seen.add(ep)
            }
            this.saveData("directory_" + id, {title: title, cover: cover, chapters: Object.fromEntries(chapters), metadata: metadata})
            let description = document.querySelectorAll(".profile-desc")[0]
            return {title: title, cover: cover, description: description ? description.text.trim() : "", tags: {}, chapters: chapters, chaptersComplete: true}
        },
        loadEp: async (id, ep) => {
            if (typeof id !== "string" || /\s/.test(id) || !/^[1-9]\d*$/.test(id) || typeof ep !== "string" || /\s/.test(ep) || !/^[1-9]\d*$/.test(ep)) throw "Invalid chapter ID"
            await this.comic.loadInfo(id)
            let directory = this.loadData("directory_" + id)
            if (!directory || !Object.prototype.hasOwnProperty.call(directory.metadata, ep)) throw "Unknown chapter"
            let chapter = directory.metadata[ep], path = this.target(chapter.path, id, ep).path
            let document = await this.document(path)
            this.canonical(document, path)
            if (this.text(document, "h1") !== directory.chapters[ep] || this.text(document, '.mobile-read-top a[href="/comic/' + id + '.html"]') !== directory.title) throw "Reader title mismatch"
            this.node(document, "#comicPages")
            let scripts = document.querySelectorAll("script").filter(n => /var\s+totalPages\s*=/.test(n.text))
            if (scripts.length !== 1) throw "Missing image metadata or restricted chapter"
            // Extract only the two known literal assignments, never execute website scripts.
            let script = scripts[0].text
            if ((script.match(/var\s+totalPages\s*=/g) || []).length !== 1 || (script.match(/var\s+imgBaseUrl\s*=/g) || []).length !== 1) throw "Ambiguous image metadata"
            let count = /var\s+totalPages\s*=\s*parseInt\('([1-9]\d*)'\)\s*;/.exec(script)
            let base = /var\s+imgBaseUrl\s*=\s*'([^']+)'\s*\+\s*\('([^']+)'\s*\|\|\s*'([^'\r\n]*)'\)\s*\+\s*'\/'\s*;/.exec(script)
            if (!count || !base || Number(count[1]) !== chapter.count || base[1] !== directory.cover.slice(0, -"cover.webp".length) || base[2] !== chapter.imagePath) throw "Reader image metadata mismatch"
            let images = []
            for (let i = 1; i <= chapter.count; i++) images.push(this.imageUrl(base[1] + base[2] + "/" + i + ".webp"))
            return {images: images}
        },
        onThumbnailLoad: url => {
            this.imageUrl(url)
            return {headers: {Referer: this.baseUrl + "/"}}
        },
        onImageLoad: (url, id, ep) => {
            this.imageUrl(url)
            return {headers: {Referer: this.baseUrl + "/"}}
        }
    }
}
