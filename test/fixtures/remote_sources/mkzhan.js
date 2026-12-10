class Mkzhan extends ComicSource {
    name = "漫客栈"
    key = "mkzhan"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/mkzhan.js"
    account = null
    baseUrl = "https://comic.mkzcdn.com"

    async request(path, allowEmpty = false) {
        let res = await Network.get(this.baseUrl + path)
        if (res.status !== 200) throw "MKZ HTTP " + res.status
        let json = JSON.parse(res.body)
        if (allowEmpty && String(json.code) === "199") return {list: [], count: 0}
        if (String(json.code) !== "200" || !json.data) throw "MKZ API: " + (json.message || json.code)
        return json.data
    }

    imageUrl(url) {
        if (typeof url !== "string" || !/^https?:\/\//.test(url)) throw "Invalid MKZ image URL"
        return url.replace(/^http:\/\/oss\.mkzcdn\.com\//, "https://oss.mkzcdn.com/")
    }

    parseComic(c) {
        if (!/^\d+$/.test(String(c.comic_id)) || !c.title) throw "Invalid MKZ comic"
        return {id: String(c.comic_id), title: c.title, cover: this.imageUrl(c.cover), subTitle: c.author_title || ""}
    }

    async list(path, page, size) {
        let data = await this.request(path, true)
        if (!Array.isArray(data.list)) throw "Missing MKZ list"
        let count = Number(data.count)
        return {comics: data.list.map(c => this.parseComic(c)),
            maxPage: Number.isFinite(count) ? Math.ceil(count / size) : (data.list.length < size ? page : null)}
    }

    explore = [{
        title: "漫客栈推荐", type: "multiPageComicList",
        load: (page) => this.list(`/search/filter/?audience=0&order=3&page_num=${page}&page_size=18&theme_id=0`, page, 18)
    }]

    search = {
        optionList: [],
        load: (keyword, options, page) => this.list(`/search/keyword/?keyword=${encodeURIComponent(keyword)}&page_num=${page}&page_size=20`, page, 20)
    }

    comic = {
        loadInfo: async (id) => {
            if (!/^\d+$/.test(id)) throw "Invalid MKZ comic ID"
            let c = await this.request(`/comic/info/?comic_id=${id}`)
            if (String(c.comic_id) !== String(id) || !c.title) throw "MKZ comic identity mismatch"
            let items = await this.request(`/chapter/v1/?comic_id=${id}`)
            if (!Array.isArray(items)) throw "Missing MKZ chapters"
            let chapters = new Map()
            let access = {}
            for (let ch of items) {
                let ep = String(ch.chapter_id)
                if (!/^\d+$/.test(ep) || !ch.title || chapters.has(ep)) throw "Invalid MKZ chapter"
                let video = String(ch.is_video) === "1"
                let paid = String(ch.is_vip) === "1" || Number(ch.price) > 0
                chapters.set(ep, ch.title + (video ? " [视频]" : paid ? " [付费]" : ""))
                access[ep] = {video: video, paid: paid}
            }
            if (!chapters.size) throw "Missing MKZ chapters"
            this.saveData("access_" + id, access)
            return {title: c.title, cover: this.imageUrl(c.cover), description: c.content || "",
                chapters: chapters, chaptersComplete: true}
        },
        loadEp: async (id, ep) => {
            let access = this.loadData("access_" + id)
            if (!access || !access[ep]) {
                await this.comic.loadInfo(id)
                access = this.loadData("access_" + id)
            }
            if (!access[ep]) throw "Unknown MKZ chapter"
            if (access[ep].video) throw "MKZ video chapter is not supported"
            if (access[ep].paid) throw "MKZ chapter requires paid access"
            let data = await this.request(`/chapter/content/?chapter_id=${encodeURIComponent(ep)}&comic_id=${encodeURIComponent(id)}`)
            if (!Array.isArray(data) || !data.length) throw "Missing MKZ images"
            return {images: data.map(p => this.imageUrl(p.image))}
        },
        onImageLoad: () => ({headers: {Referer: "https://www.mkzhan.com/"}})
    }
}
