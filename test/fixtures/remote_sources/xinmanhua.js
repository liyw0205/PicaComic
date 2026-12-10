class Xinmanhua extends ComicSource {
    name = "新人漫画"
    key = "xinmanhua"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/xinmanhua.js"
    account = null
    baseUrl = "https://xapi.xinmanhua.net"

    async request(path, body) {
        let res = body === undefined ? await Network.get(this.baseUrl + path) :
            await Network.post(this.baseUrl + path, {"Content-Type": "application/x-www-form-urlencoded"}, body)
        if (res.status !== 200) throw "Xinmanhua HTTP " + res.status
        let json = JSON.parse(res.body)
        if (!json.data || json.errors) throw "Xinmanhua API error"
        return json
    }

    imageUrl(url) {
        if (typeof url !== "string" || !/^https?:\/\/works\.xinmanhua\.net\//.test(url)) throw "Invalid Xinmanhua image URL"
        return url
    }

    parseComic(item) {
        let c = item.attributes
        if (item.type !== "worksinfos" || !c || !/^\d+$/.test(c.wid) || !c.title) throw "Invalid Xinmanhua comic"
        return {id: c.wid, title: c.title, cover: this.imageUrl(c.logo_detail || c.logo),
            subTitle: c.author || ""}
    }

    async list(path, page, body) {
        let json = await this.request(path, body)
        if (!Array.isArray(json.data)) throw "Missing Xinmanhua list"
        let pages = Number(json.meta && json.meta.pagination && json.meta.pagination.total_pages)
        return {comics: json.data.map(c => this.parseComic(c)),
            maxPage: Number.isFinite(pages) && pages > 0 ? pages : (json.data.length ? null : page)}
    }

    explore = [{title: "新人漫画", type: "multiPageComicList",
        load: page => this.list("/search/catalog?keyword=all&ischarge=2&isfinish=2&order=0&page=" + page, page)}]
    search = {optionList: [], load: (keyword, options, page) =>
        this.list("/search/selfdefine", page, "keyword=" + encodeURIComponent(keyword) + "&page=" + page)}

    comic = {
        loadInfo: async id => {
            if (!/^\d+$/.test(id)) throw "Invalid Xinmanhua comic ID"
            let json = await this.request("/worksinfos/" + id + "?include=chapters.digests")
            let c = json.data.attributes
            if (!c || String(c.wid) !== id) throw "Xinmanhua comic identity mismatch"
            let brief = this.parseComic(json.data)
            if (String(c.isonline) === "0") throw "Xinmanhua comic is unavailable"
            let relation = json.data.relationships && json.data.relationships.chapters
            if (!relation || !Array.isArray(relation.data) || !Array.isArray(json.included)) throw "Missing Xinmanhua directory"
            let byId = new Map()
            for (let item of json.included.filter(i => i.type === "chapters")) {
                if (byId.has(item.id)) throw "Duplicate Xinmanhua chapter"
                byId.set(item.id, item.attributes)
            }
            let chapters = new Map(), access = {}
            for (let item of relation.data) {
                let ch = byId.get(item.id)
                if (item.type !== "chapters" || !/^\d+$/.test(item.id) || !ch || String(ch.wid) !== id || !ch.title || chapters.has(item.id)) throw "Xinmanhua directory identity mismatch"
                let paid = String(ch.ischarge) === "1" || String(ch.isvipchap) === "1"
                chapters.set(item.id, ch.title + (paid ? " [付费]" : ""))
                access[item.id] = {paid: paid, pages: Number(ch.pages)}
            }
            if (!chapters.size || (Number.isFinite(Number(c.chapter_count)) && Number(c.chapter_count) !== chapters.size)) throw "Incomplete Xinmanhua directory"
            this.saveData("access_" + id, access)
            return {title: brief.title, cover: brief.cover, description: c.description || c.intro || "",
                tags: {"作者": c.author ? [c.author] : [], "类型": (c.workscate || "").split("/").filter(Boolean)},
                chapters: chapters, chaptersComplete: true}
        },
        loadEp: async (id, ep) => {
            let access = this.loadData("access_" + id)
            if (!access || !access[ep]) {
                await this.comic.loadInfo(id)
                access = this.loadData("access_" + id)
            }
            if (!access[ep]) throw "Unknown Xinmanhua chapter"
            if (access[ep].paid) throw "Xinmanhua chapter requires paid access"
            let images = new Map(), totalPages = 1
            for (let page = 1; page <= totalPages; page++) {
                let json = await this.request("/chapters/" + encodeURIComponent(ep) + "/qualitywebs?page=" + page)
                if (!Array.isArray(json.data) || !json.data.length) throw "Missing Xinmanhua images"
                let pagination = json.meta && json.meta.pagination
                if (pagination) {
                    totalPages = Number(pagination.total_pages)
                    if (!Number.isInteger(totalPages) || totalPages < page || totalPages > 20 || Number(pagination.current_page) !== page) throw "Invalid Xinmanhua image pagination"
                }
                for (let item of json.data) {
                    let p = item.attributes
                    if (item.type !== "qualitywebs" || !p || String(p.wid) !== id || String(p.chapid) !== ep || !Number.isInteger(Number(p.pageid)) || Number(p.pageid) < 1 || images.has(Number(p.pageid))) throw "Xinmanhua image identity mismatch"
                    images.set(Number(p.pageid), this.imageUrl(p.url))
                }
            }
            if (!Number.isInteger(access[ep].pages) || images.size !== access[ep].pages) throw "Incomplete Xinmanhua chapter images"
            return {images: [...images].sort((a, b) => a[0] - b[0]).map(p => p[1])}
        },
        onImageLoad: url => {
            this.imageUrl(url)
            return {headers: {Referer: "https://www.xinmanhua.net/"}, onResponse: bytes => {
                let data = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes)
                let jpeg = offset => data.length > offset + 3 && data[offset] === 255 && data[offset + 1] === 216 && data[offset + 2] === 255
                if (jpeg(0)) return data.slice().buffer
                let header = "http://www.xinmanhua.net"
                if (![...header].every((c, i) => data[i] === c.charCodeAt(0)) || !jpeg(80)) throw "Unsupported Xinmanhua image header"
                return data.slice(80).buffer
            }}
        }
    }
}
