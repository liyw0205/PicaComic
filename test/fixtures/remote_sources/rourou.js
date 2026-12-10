class Rourou extends ComicSource {
    name = "肉肉漫画"
    key = "rourou"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/rourou.js"
    account = null
    baseUrl = "https://18rouman.org"

    async document(path) {
        let res = await Network.get(this.baseUrl + path, {Referer: this.baseUrl + "/"})
        if (res.status !== 200) throw "rourou HTTP " + res.status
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
        let match = (ep === undefined ? /^\/mangaread\/(\d+)\.html$/ : /^\/mangaread\/(\d+)\/(\d+)\.html$/).exec(path)
        if (!match) throw "Invalid comic or chapter URL"
        let comic = match[1]
        let chapter = match[2]
        if ((id !== undefined && comic !== id) || (ep !== undefined && ep !== "" && chapter !== ep)) throw "Comic or chapter identity mismatch"
        return {id: comic, ep: chapter, path: path}
    }

    imageUrl(url, id, ep) {
        if (typeof url !== "string" || /[\s\\]/.test(url) || /(?:^|\/)\.\.?(?:\/|$)/.test(url) ||
            !/^https:\/\/p\d+p?\.18rouman\.vip\/manga_pics\/[a-zA-Z0-9_/-]+\.(?:webp|jpg|png)$/.test(url)) throw "Invalid image URL"

        return url
    }

    canonical(document, path) {
        let canonical = document.querySelectorAll('link[rel="canonical"]')
        if (canonical.length !== 1 || this.path(canonical[0].attributes.href) !== path) throw "Canonical identity mismatch"
    }

    cards(document) {
        let comics = new Map()
        for (let card of document.querySelectorAll(".stui-vodlist__box")) {
            let link = this.node(card, "a.stui-vodlist__thumb")
            let id = this.target(link.attributes.href).id
            comics.set(id, {id: id, title: this.text(card, ".title a"), cover: this.imageUrl(link.attributes["data-original"])})
        }
        return [...comics.values()]
    }

    nextPage(url, keyword) {
        let path = this.path(url)
        let match = path.match(/^\/searchmanga\/([^/]+)\/page\/(\d+)$/)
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

    explore = [{title: "肉肉漫画", type: "singlePageWithMultiPart", load: async () => {
        let comics = this.cards(await this.document("/"))
        if (!comics.length) throw "Missing home list"
        return {"推荐": comics}
    }}]

    search = {optionList: [], load: async (keyword, options, page) => {
        if (typeof keyword !== "string" || !Number.isInteger(page) || page < 1) throw "Invalid search input"
        let document = await this.document("/searchmanga/" + encodeURIComponent(keyword) + "/page/" + page)
        let comics = this.cards(document)
        if (this.text(document, ".head .text") !== "肉漫库：搜索结果：" + keyword) throw "Search identity mismatch"
        this.node(document, "ul.stui-vodlist")
        if (!comics.length) return {comics: [], maxPage: page}
        if (Number(this.text(document, ".stui-page__item .active")) !== page) throw "Search page mismatch"
        let more = this.more(document, ".stui-page__item a[href]", keyword, page)
        return {comics: comics, maxPage: more ? null : page}
    }}

    comic = {
        loadInfo: async id => {
            if (typeof id !== "string" || !/^\d+$/.test(id)) throw "Invalid comic ID"
            let path = "/mangaread/" + id + ".html"
            let document = await this.document(path)
            this.canonical(document, path)
            let title = this.text(document, ".stui-content__detail h1.title")
            let cover = this.imageUrl(this.node(document, ".stui-content__thumb img").attributes["data-original"], id)
            let chapters = new Map(), paths = {}
            let links = document.querySelectorAll(".stui-content__playlist a")
            for (let link of links) {
                let target = this.target(link.attributes.href, id, "")
                let name = link.text.trim()
                if (!name || chapters.has(target.ep)) throw "Invalid chapter directory"
                chapters.set(target.ep, name)
                paths[target.ep] = target.path
            }
            if (!chapters.size) throw "Missing chapter directory"
            let description = document.querySelectorAll(".stui-content__detail .detail-sketch")[0]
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
            if (this.text(document, "center h1").replace(/^《|》$/g, "") !== directory.title.replace(/^《|》$/g, "") ||
                this.text(document, "center h2") !== directory.chapters[ep]) throw "Reader title mismatch"
            let images = []
            // Read the complete static container; do not follow next-chapter links.
            // Preserve repeated panel references present in the public reader.
            for (let node of document.querySelectorAll("center > div > img.lazyload")) {
                let url = this.imageUrl(node.attributes["data-original"], id, ep)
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
