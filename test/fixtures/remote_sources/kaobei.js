class Kaobei extends ComicSource {
    name = "拷贝漫画（kaobei.org）"
    key = "kaobei"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/kaobei.js"
    account = null
    baseUrl = "https://www.kaobei.org"

    async document(path) {
        let res = await Network.get(this.baseUrl + path)
        if (res.status !== 200) throw "Kaobei HTTP " + res.status
        return {document: new HtmlDocument(res.body), html: res.body}
    }

    sitePath(url) {
        if (typeof url !== "string") throw "Missing Kaobei URL"
        let path = url.startsWith(this.baseUrl + "/") ? url.slice(this.baseUrl.length) : url
        if (!/^\/[a-zA-Z0-9_-]+\/[a-zA-Z0-9_-]+\/(?:\d+\.html)?$/.test(path)) throw "Invalid Kaobei URL"
        return path
    }

    imageUrl(url) {
        if (typeof url !== "string") throw "Missing Kaobei image"
        if (url.startsWith("//")) url = "https:" + url
        if (url.startsWith("/")) url = this.baseUrl + url
        if (!/^https?:\/\//.test(url)) throw "Invalid Kaobei image URL"
        return url.replace(/^http:\/\/(tukaobei\.haotu90\.top|new\.502215\.com)\//, "https://$1/")
    }

    decodeImageData(value) {
        let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
        if (!/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(value)) throw "Invalid Kaobei Base64"
        let bytes = []
        for (let i = 0; i < value.length; i += 4) {
            let a = alphabet.indexOf(value[i]), b = alphabet.indexOf(value[i + 1])
            let c = alphabet.indexOf(value[i + 2]), d = alphabet.indexOf(value[i + 3])
            bytes.push((a << 2) | (b >> 4))
            if (c >= 0) bytes.push(((b & 15) << 4) | (c >> 2))
            if (d >= 0) bytes.push(((c & 3) << 6) | d)
        }
        return decodeURIComponent(bytes.map(b => "%" + b.toString(16).padStart(2, "0")).join(""))
    }

    parseComic(e) {
        let link = e.querySelector(".mh-item-tip > a") || e.querySelector(".title a")
        let cover = e.querySelector(".mh-cover")
        let image = cover && (cover.attributes['style'] || "").match(/url\(["']?([^)'"\s]+)["']?\)/)
        if (!link || !image) throw "Invalid Kaobei comic card"
        let path = this.sitePath(link.attributes['href'])
        let title = link.attributes['title'] || link.text.trim()
        if (!title) throw "Missing Kaobei comic title"
        return {id: path.slice(1, -1), title: title.replace(/漫画$/, ""), cover: this.imageUrl(image[1])}
    }

    async list(path, page) {
        let {document} = await this.document(path)
        let comics = document.querySelectorAll(".mh-list > li").map(e => this.parseComic(e))
        let next = document.querySelectorAll("a[href]").some(a => /下一页/.test(a.text))
        return {comics: comics, maxPage: next ? null : page}
    }

    explore = [{title: "拷贝漫画（kaobei.org）", type: "multiPageComicList",
        load: (page) => page === 1 ? this.list("/", 1) : Promise.resolve({comics: [], maxPage: 1})}]

    search = {optionList: [], load: (keyword, options, page) =>
        this.list(`/statics/search.aspx?key=${encodeURIComponent(keyword)}&page=${page}`, page)}

    comic = {
        loadInfo: async (id) => {
            let path = this.sitePath("/" + id + "/")
            let {document} = await this.document(path)
            let title = document.querySelectorAll(".info > .title")[0]
            let cover = document.querySelector(".cover img")
            if (!title || !cover) throw "Missing Kaobei detail"
            let chapters = new Map()
            for (let a of document.querySelectorAll("#chapterlistload a")) {
                let chapter = this.sitePath(a.attributes['href'])
                if (!chapter.startsWith(path)) throw "Kaobei directory crossed comic"
                let ep = chapter.slice(path.length).replace(/\.html$/, "")
                if (!/^\d+$/.test(ep) || chapters.has(ep) || !a.text.trim()) throw "Invalid Kaobei chapter"
                chapters.set(ep, a.text.trim())
            }
            if (!chapters.size) throw "Missing Kaobei chapters"
            let intro = document.querySelector("#a_closes")
            return {title: title.text.trim().replace(/\s+\d+(?:\.\d+)?分\s*$/, ""),
                cover: this.imageUrl(cover.attributes['src']), description: intro ? intro.text.trim() : "",
                chapters: chapters, chaptersComplete: true}
        },
        loadEp: async (id, ep) => {
            let path = this.sitePath("/" + id + "/" + ep + ".html")
            let {html} = await this.document(path)
            let match = html.match(/qTcms_S_m_murl_e\s*=\s*["']([^"']+)["']/)
            if (!match) throw "Missing Kaobei image data"
            let decoded = this.decodeImageData(match[1])
            let images = decoded.split("$qingtiandy$").filter(Boolean).map(u => this.imageUrl(u))
            if (!images.length) throw "Missing Kaobei images"
            return {images: images}
        },
        onImageLoad: () => ({headers: {Referer: "https://www.kaobei.org/"}})
    }
}
