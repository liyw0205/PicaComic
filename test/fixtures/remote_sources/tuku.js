class Tuku extends ComicSource {
    name = "图库漫画"
    key = "tuku"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/tuku.js"
    account = null
    baseUrl = "https://www.tuku.cc"

    async document(path) {
        let res = await Network.get(this.baseUrl + path)
        if (res.status !== 200) throw "Tuku HTTP " + res.status
        return new HtmlDocument(res.body)
    }

    target(url, type) {
        if (typeof url !== "string") throw "Missing Tuku URL"
        let path = url.replace(/^(?:https?:)?\/\/www\.tuku\.cc(?=\/)/, "")
        let match = path.match(type === "comic" ? /^\/manga-(\d+)\/$/ : /^\/chapter(\d+)\/$/)
        if (!match) throw "Invalid Tuku " + type + " URL"
        return match[1]
    }

    imageUrl(url) {
        if (typeof url !== "string" || !/^https:\/\/[a-zA-Z0-9-]+\.tuku\.cc\//.test(url) || /[\r\n]/.test(url)) throw "Invalid Tuku image URL"
        return url
    }

    text(node, selector) {
        let found = node.querySelectorAll(selector)[0]
        if (!found || !found.text.trim()) throw "Missing Tuku node: " + selector
        return found.text.trim()
    }

    cards(document) {
        let comics = new Map()
        for (let card of document.querySelectorAll(".swiper-card-item")) {
            let link = card.querySelectorAll("a.swiper-card-item-img[href]")[0]
            let image = card.querySelectorAll("img")[0]
            if (!link || !image) throw "Missing Tuku card"
            let id = this.target(link.attributes.href, "comic")
            comics.set(id, {id: id, title: this.text(card, "h3 a, a.card-item-title"),
                cover: this.imageUrl(image.attributes["data-original"] || image.attributes.src)})
        }
        return [...comics.values()]
    }

    explore = [{title: "图库漫画", type: "singlePageWithMultiPart", load: async () => {
        let comics = this.cards(await this.document("/"))
        if (!comics.length) throw "Missing Tuku home list"
        return {"推荐": comics}
    }}]

    search = {optionList: [], load: async (keyword, options, page) => {
        if (!Number.isInteger(page) || page < 1) throw "Invalid Tuku search page"
        let document = await this.document("/search?title=" + encodeURIComponent(keyword) + "&page=" + page)
        let list = document.querySelectorAll(".search-card")[0]
        if (!list) throw "Missing Tuku search list"
        let comics = this.cards(list)
        if (!document.querySelectorAll(".page").length) throw "Missing Tuku search pagination"
        let more = document.querySelectorAll(".page a[data-index]").some(a => Number(a.attributes["data-index"]) > page)
        return {comics: comics, maxPage: more ? null : page}
    }}

    comic = {
        loadInfo: async id => {
            if (!/^\d+$/.test(id)) throw "Invalid Tuku comic ID"
            let document = await this.document("/manga-" + id + "/")
            let coverLink = document.querySelectorAll("a.manga-cover")[0]
            if (!coverLink || this.target(coverLink.attributes.href, "comic") !== id) throw "Tuku comic identity mismatch"
            let cover = coverLink.querySelectorAll("img")[0]
            if (!cover) throw "Missing Tuku cover"
            let chapters = new Map(), counts = {}
            // The raw HTML contains the full directory; page JavaScript truncates it.
            for (let link of document.querySelectorAll(".manga-chapter-wrap .manga-chapter-item")) {
                let ep = this.target(link.attributes.href, "chapter")
                let name = this.text(link, ".title-text span")
                let count = link.text.match(/\((\d+)p\)/i)
                if (!count || Number(count[1]) < 1 || chapters.has(ep)) throw "Invalid Tuku directory"
                chapters.set(ep, name)
                counts[ep] = Number(count[1])
            }
            if (!chapters.size) throw "Missing Tuku chapters"
            let title = this.text(document, ".manga-info-wrap h1")
            let info = {title: title, cover: this.imageUrl(cover.attributes["data-original"] || cover.attributes.src),
                description: this.text(document, ".manga-info-wrap .multi-ellipsis"),
                tags: {"作者": document.querySelectorAll(".manga-info-wrap p a").map(a => a.text.trim()),
                    "类型": document.querySelectorAll(".manga-info-wrap h2 a").map(a => a.text.trim())},
                chapters: chapters, chaptersComplete: true}
            this.saveData("counts_" + id, counts)
            return info
        },
        loadEp: async (id, ep) => {
            if (!/^\d+$/.test(id) || !/^\d+$/.test(ep)) throw "Invalid Tuku chapter ID"
            let counts = this.loadData("counts_" + id)
            if (!counts || !counts[ep]) {
                await this.comic.loadInfo(id)
                counts = this.loadData("counts_" + id)
            }
            if (!counts[ep]) throw "Unknown Tuku chapter"
            let document = await this.document("/chapter" + ep + "/")
            if (!document.querySelectorAll('a[href="/manga-' + id + '/"]').length) throw "Tuku reader identity mismatch"
            let images = document.querySelectorAll(".content img").map(image => {
                let url = this.imageUrl(image.attributes["data-original"] || image.attributes.src)
                if (!(new RegExp("[?&]cid=" + ep + "(?:&|$)")).test(url)) throw "Tuku image identity mismatch"
                return url
            })
            if (images.length !== counts[ep] || new Set(images).size !== images.length) throw "Incomplete Tuku chapter images"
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
