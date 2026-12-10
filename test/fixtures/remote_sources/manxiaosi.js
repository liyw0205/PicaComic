class Manxiaosi extends ComicSource {
    name = "漫小肆"
    key = "manxiaosi"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/manxiaosi.js"
    account = null
    baseUrl = "https://www.jjmh.top"

    async document(path) {
        let res = await Network.get(this.baseUrl + path, {Referer: this.baseUrl + "/"})
        if (res.status !== 200) throw "manxiaosi HTTP " + res.status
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
        let match = (ep === undefined ? /^\/book\/(\d+)$/ : /^\/chapter\/(\d+)$/).exec(path)
        if (!match) throw "Invalid comic or chapter URL"
        let comic = (ep === undefined ? match[1] : id)
        let chapter = (ep === undefined ? undefined : match[1])
        if ((id !== undefined && comic !== id) || (ep !== undefined && ep !== "" && chapter !== ep)) throw "Comic or chapter identity mismatch"
        return {id: comic, ep: chapter, path: path}
    }

    imageUrl(url, id, ep) {
        if (typeof url !== "string" || /[\s\\]/.test(url) || /(?:^|\/)\.\.?(?:\/|$)/.test(url) ||
            !/^https:\/\/www\.jjmhw13\.one\/static\/upload\/book\/\d+\/(?:cover|\d+\/\d+)\.(?:jpg|png|webp)$/.test(url)) throw "Invalid image URL"
        if (id !== undefined && !url.includes("/book/" + id + "/")) throw "Image comic mismatch"
        if (ep !== undefined && !url.includes("/book/" + id + "/" + ep + "/")) throw "Image chapter mismatch"
        return url
    }

    canonical(document, path) {
        let canonical = document.querySelectorAll('link[rel="canonical"]')
        if (canonical.length !== 1 || this.path(canonical[0].attributes.href) !== path) throw "Canonical identity mismatch"
    }

    cards(document) {
        let comics = new Map()
        for (let card of document.querySelectorAll(".mh-item")) {
            let link = this.node(card, "h2.title a")
            let id = this.target(link.attributes.href).id
            let style = this.node(card, ".mh-cover").attributes.style || ""
            let image = style.match(/^\s*background-image:\s*url\((?:'([^']+)'|"([^"]+)"|([^'"()\s]+))\)\s*;?\s*$/)
            if (!image) throw "Invalid cover style"
            comics.set(id, {id: id, title: this.text(card, "h2.title a"), cover: this.imageUrl(image[1] || image[2] || image[3], id)})
        }
        return [...comics.values()]
    }

    nextPage(url, keyword) {
        let path = this.path(url)
        throw "Unexpected search pagination"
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

    explore = [{title: "漫小肆", type: "singlePageWithMultiPart", load: async () => {
        let comics = this.cards(await this.document("/"))
        if (!comics.length) throw "Missing home list"
        return {"推荐": comics}
    }}]

    search = {optionList: [], load: async (keyword, options, page) => {
        if (typeof keyword !== "string" || !Number.isInteger(page) || page < 1) throw "Invalid search input"
        if (page > 1) return {comics: [], maxPage: 1}
        let document = await this.document("/search?keyword=" + encodeURIComponent(keyword))
        let comics = this.cards(document)
        let count = Number(this.text(document, "#counts"))
        if (!Number.isInteger(count) || count !== comics.length) throw "Incomplete search results"
        return {comics: comics, maxPage: 1}
    }}

    comic = {
        loadInfo: async id => {
            if (typeof id !== "string" || !/^\d+$/.test(id)) throw "Invalid comic ID"
            let path = "/book/" + id + ""
            let document = await this.document(path)
            let title = this.text(document, ".info h1")
            let cover = this.imageUrl(this.node(document, ".cover img").attributes["src"], id)
            let chapters = new Map(), paths = {}
            let links = document.querySelectorAll(".detail-list-select a")
            for (let link of links) {
                let target = this.target(link.attributes.href, id, "")
                let name = link.text.trim()
                if (!name || chapters.has(target.ep)) throw "Invalid chapter directory"
                chapters.set(target.ep, name)
                paths[target.ep] = target.path
            }
            if (!chapters.size) throw "Missing chapter directory"
            let description = document.querySelectorAll(".info .content")[0]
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
            let links = document.querySelectorAll('a[href="/book/' + id + '"]')
            if (!links.length) throw "Reader identity mismatch"
            let images = [], seen = new Set()
            // Read the complete static container; do not follow next-chapter links.
            for (let node of document.querySelectorAll(".comiclist img")) {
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
