class Kxmanhua extends ComicSource {
    name = "开心看漫画"
    key = "kxmanhua"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/kxmanhua.js"
    account = null
    baseUrl = "https://kxmanhua.com"

    async document(path) {
        let res = await Network.get(this.baseUrl + path, {Referer: this.baseUrl + "/"})
        if (res.status !== 200) throw "kxmanhua HTTP " + res.status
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
        let match = (ep === undefined ? /^\/manga\/(\d+)$/ : /^\/manga\/(\d+)\/detail\/(\d+)$/).exec(path)
        if (!match) throw "Invalid comic or chapter URL"
        let comic = match[1]
        let chapter = match[2]
        if ((id !== undefined && comic !== id) || (ep !== undefined && ep !== "" && chapter !== ep)) throw "Comic or chapter identity mismatch"
        return {id: comic, ep: chapter, path: path}
    }

    imageUrl(url, id, ep) {
        if (typeof url !== "string" || /[\s\\]/.test(url) || /(?:^|\/)\.\.?(?:\/|$)/.test(url) ||
            !/^https:\/\/img\.imh99\.top\/webtoon\/(?:cover-image\/[a-zA-Z0-9_-]+|content\/\d+\/\d+\/[a-zA-Z0-9_-]+)\.(?:webp|jpg|png)$/.test(url)) throw "Invalid image URL"

        return url
    }

    canonical(document, path) {
        let canonical = document.querySelectorAll('link[rel="canonical"]')
        if (canonical.length !== 1 || this.path(canonical[0].attributes.href) !== path) throw "Canonical identity mismatch"
    }

    cards(document) {
        let comics = new Map()
        for (let card of document.querySelectorAll(".product__item")) {
            let link = this.node(card, ".product__item__text h6 a")
            let cover = this.node(card, ".product__item__pic")
            let id = this.target(link.attributes.href).id
            comics.set(id, {id: id, title: this.text(card, ".product__item__text h6 a"), cover: this.imageUrl(cover.attributes["data-setbg"])})
        }
        return [...comics.values()]
    }

    nextPage(url, keyword) {
        let path = this.path(url)
        let match = path.match(/^\/manga\/search\?(.+)$/)
        if (!match) throw "Invalid search link"
        let params = new Map()
        for (let part of match[1].split("&")) {
            let pair = part.split("=")
            if (pair.length !== 2 || params.has(pair[0]) || !["keyword", "page", "orderby"].includes(pair[0])) throw "Invalid search query"
            params.set(pair[0], decodeURIComponent(pair[1].replace(/\+/g, " ")))
        }
        if (params.get("keyword") !== keyword || !/^\d+$/.test(params.get("page"))) throw "Search identity mismatch"
        return Number(params.get("page"))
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

    explore = [{title: "开心看漫画", type: "singlePageWithMultiPart", load: async () => {
        let comics = this.cards(await this.document("/"))
        if (!comics.length) throw "Missing home list"
        return {"推荐": comics}
    }}]

    search = {optionList: [], load: async (keyword, options, page) => {
        if (typeof keyword !== "string" || !Number.isInteger(page) || page < 1) throw "Invalid search input"
        let document = await this.document("/manga/search?keyword=" + encodeURIComponent(keyword) + "&page=" + page)
        let comics = this.cards(document)
        let total = this.text(document, ".row > .col-lg-12 > h5").match(/^共找到(\d+)个结果$/)
        if (!total) throw "Missing search result count"
        if (!comics.length) {
            if (Number(total[1]) !== 0) throw "Missing search cards"
            return {comics: [], maxPage: page}
        }
        if (Number(this.text(document, ".product__pagination .current-page")) !== page) throw "Search page mismatch"
        let more = this.more(document, ".product__pagination a[href]", keyword, page)
        return {comics: comics, maxPage: more ? null : page}
    }}

    comic = {
        loadInfo: async id => {
            if (typeof id !== "string" || !/^\d+$/.test(id)) throw "Invalid comic ID"
            let path = "/manga/" + id + ""
            let document = await this.document(path)
            this.canonical(document, path)
            let title = this.text(document, ".anime__details__title h3")
            let cover = this.imageUrl(this.node(document, ".anime__details__pic").attributes["data-setbg"], id)
            let chapters = new Map(), paths = {}
            let links = document.querySelectorAll(".chapter_list a").reverse()
            for (let link of links) {
                let target = this.target(link.attributes.href, id, "")
                let name = link.text.trim()
                if (!name || chapters.has(target.ep)) throw "Invalid chapter directory"
                chapters.set(target.ep, name)
                paths[target.ep] = target.path
            }
            if (!chapters.size) throw "Missing chapter directory"
            let description = document.querySelectorAll(".anime__details__text > p")[0]
            let info = {title: title, cover: cover, description: description ? description.text.trim() : "",
                tags: {}, chapters: chapters, chaptersComplete: true}
            this.saveData("directory_" + id, {title: title, chapters: Object.fromEntries(chapters), paths: paths})
            return info
        },
        loadEp: async (id, ep) => {
            if (typeof id !== "string" || !/^\d+$/.test(id) || typeof ep !== "string" || !/^\d+$/.test(ep)) throw "Invalid chapter ID"
            let directory = this.loadData("directory_" + id)
            if (!directory || !directory.paths || !Object.prototype.hasOwnProperty.call(directory.paths, ep)) {
                await this.comic.loadInfo(id)
                directory = this.loadData("directory_" + id)
            }
            if (!directory || !Object.prototype.hasOwnProperty.call(directory.paths, ep)) throw "Unknown chapter"
            let path = this.target(directory.paths[ep], id, ep).path
            let document = await this.document(path)
            this.canonical(document, path)
            if (this.node(document, 'meta[name="manga-name"]').attributes.content !== directory.title ||
                this.node(document, 'meta[name="chap-title"]').attributes.content !== directory.chapters[ep]) throw "Reader title mismatch"
            let images = [], seen = new Set()
            // Read the complete static container; do not follow next-chapter links.
            for (let node of document.querySelectorAll(".blog__details__content img")) {
                let url = this.imageUrl(node.attributes["src"], id, ep)
                if (!url.includes("/webtoon/content/")) throw "Unexpected reader image"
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
